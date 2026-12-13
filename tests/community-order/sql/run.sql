\set ON_ERROR_STOP on
-- Isolated local Supabase CI only. Never run against production.
insert into auth.users(id,aud,role)
values
 ('00000000-0000-0000-0000-000000000001','authenticated','authenticated'),
 ('00000000-0000-0000-0000-000000000002','authenticated','authenticated'),
 ('00000000-0000-0000-0000-000000000003','authenticated','authenticated')
on conflict (id) do nothing;

-- Ensure tenant-aware payroll master inserts execute in the fixture Owner context.
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);

-- Seed Community payroll masters. Tariffs are maintained by Owner.
insert into public.employees(employee_id,name,division,rate_per_piece,active)
values ('PRINTER-1','Penyablon CI','Sablon',0,true);
insert into public.production_piecework_rates(rate_id,application_type,division,rate_per_piece,active)
values ('COMM-PLAST-JAHIT','Sablon Plastisol','Jahit',3000,true),
       ('COMM-PLAST-SABLON','Sablon Plastisol','Sablon',2000,true)
on conflict (application_type,division) do update
set rate_per_piece=excluded.rate_per_piece,active=true;

-- CS creates a project and its first deposit through the transactional RPC.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
insert into public.community_projects(project_name,customer_name,customer_phone)
values ('Uji Komunitas','Komunitas CI','08123456789')
returning project_id \gset
select public.community_add_deposit(
  :'project_id'::uuid,current_date,'Jersey','Dryfit','M',10,75000,'Sablon Plastisol'
) as item_id \gset
select set_config('test.community_project_id', :'project_id', false);
select set_config('test.community_item_id', :'item_id', false);
reset role;

-- Revision is audited and must not reduce quantity below prior allocations.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
select public.community_revise_deposit_item(current_setting('test.community_item_id')::uuid,12,'Tambahan pesanan');
do $$ declare n integer; old_q integer; new_q integer;
begin
 select count(*),min(old_quantity),min(new_quantity) into n,old_q,new_q
 from public.community_deposit_revisions
 where deposit_item_id=current_setting('test.community_item_id')::uuid;
 if n<>1 or old_q<>10 or new_q<>12 then raise exception 'Community revision audit failed'; end if;
end $$;
reset role;

-- Partial allocation is accepted; over-allocation must be rejected.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
select public.community_create_batch(current_setting('test.community_project_id')::uuid,current_date,
 jsonb_build_array(jsonb_build_object('deposit_item_id',current_setting('test.community_item_id'),'quantity',8))) as batch_id \gset
select set_config('test.community_batch_id', :'batch_id', false);
select allocation_id::text as allocation_id from public.community_batch_allocations
where batch_id=current_setting('test.community_batch_id')::uuid \gset
select set_config('test.community_allocation_id', :'allocation_id', false);
do $$ begin
  begin
    perform public.community_create_batch(current_setting('test.community_project_id')::uuid,current_date,
      jsonb_build_array(jsonb_build_object('deposit_item_id',current_setting('test.community_item_id'),'quantity',5)));
    raise exception 'Community over-allocation was accepted';
  exception when others then
    if sqlerrm='Community over-allocation was accepted' then raise; end if;
  end;
end $$;
reset role;

-- CS may assign Plastisol Jahit and Sablon separately; each stage is capped by batch allocation.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
select public.community_assign_worker(current_setting('test.community_allocation_id')::uuid,'TAILOR-1','Jahit',8,'Jahit batch CI') as jahit_assignment \gset
select set_config('test.community_jahit_assignment', :'jahit_assignment', false);
select public.community_assign_worker(current_setting('test.community_allocation_id')::uuid,'PRINTER-1','Sablon',8,'Sablon batch CI') as sablon_assignment \gset
select set_config('test.community_sablon_assignment', :'sablon_assignment', false);
do $$ begin
  begin
    perform public.community_assign_worker(current_setting('test.community_allocation_id')::uuid,'TAILOR-2','Jahit',1,'Over allocation');
    raise exception 'Community assignment over-allocation was accepted';
  exception when others then
    if sqlerrm='Community assignment over-allocation was accepted' then raise; end if;
  end;
end $$;
reset role;

-- Produksi reports partial completion. The RPC derives employee, division, rate and OPEN period.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false);
select public.community_report_completion(
 current_setting('test.community_jahit_assignment')::uuid,3,current_date,
 '10000000-0000-0000-0000-000000000001'::uuid,'Jahit parsial'
) as jahit_completion \gset
select public.community_report_completion(
 current_setting('test.community_sablon_assignment')::uuid,2,current_date,
 '10000000-0000-0000-0000-000000000002'::uuid,'Sablon parsial'
) as sablon_completion \gset
select set_config('test.community_sablon_completion', :'sablon_completion', false);
do $$ begin
  if public.community_report_completion(
    current_setting('test.community_sablon_assignment')::uuid,2,current_date,
    '10000000-0000-0000-0000-000000000002'::uuid,'Sablon parsial'
  ) is distinct from current_setting('test.community_sablon_completion')::uuid then
    raise exception 'Community completion retry was not idempotent';
  end if;
  begin
    perform public.community_report_completion(
      current_setting('test.community_jahit_assignment')::uuid,6,current_date,
      '10000000-0000-0000-0000-000000000003'::uuid,'Over completion'
    );
    raise exception 'Community completion over-assignment was accepted';
  exception when others then
    if sqlerrm='Community completion over-assignment was accepted' then raise; end if;
  end;
end $$;
reset role;

-- Cancelled batches reject new production completions, even for an assigned worker.
update public.community_production_batches
set status='CANCELLED'
where batch_id=current_setting('test.community_batch_id')::uuid;
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false);
do $cancel_guard$ begin
  begin
    perform public.community_report_completion(
      current_setting('test.community_jahit_assignment')::uuid,1,current_date,
      '10000000-0000-0000-0000-000000000004'::uuid,'Tidak boleh setelah batal'
    );
    raise exception 'Community completion was accepted for a cancelled batch';
  exception when others then
    if sqlerrm='Community completion was accepted for a cancelled batch' then raise; end if;
    if position('Batch sudah dibatalkan' in sqlerrm)=0 then raise; end if;
  end;
end $cancel_guard$;
reset role;

-- Owner can read both production-stage rows and sync Sablon without duplication.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
do $$ declare n integer; j numeric; s numeric;
begin
 select count(*),sum(amount) filter(where division='Jahit'),sum(amount) filter(where division='Sablon')
 into n,j,s from public.v_onpoint_piecework_payroll_sources
 where source_type='COMMUNITY_ORDER' and period_id='PERIOD-1';
 if n<>2 or j<>9000 or s<>4000 then
   raise exception 'Community unified payroll source mismatch: rows %, Jahit %, Sablon %',n,j,s;
 end if;
end $$;

insert into public.payroll_items(
 payroll_item_id,period_id,employee_id,employee_name,division,qty,rate,gross_amount,
 paid_amount,remaining_amount,status,notes
) values ('MANUAL-SABLON','PERIOD-1','PRINTER-1','Penyablon CI','Sablon',1,1000,1000,500,500,'SEBAGIAN','Borongan manual');
insert into public.payroll_payments(payment_id,payroll_item_id,amount)
values ('PAY-MANUAL','MANUAL-SABLON',500);
select public.community_sync_sablon_payroll('PERIOD-1');
select public.community_sync_sablon_payroll('PERIOD-1');
do $$ declare q integer; g numeric; p numeric; r numeric;
begin
 select qty,gross_amount,paid_amount,remaining_amount into q,g,p,r
 from public.payroll_items where period_id='PERIOD-1' and employee_id='PRINTER-1';
 if q<>3 or g<>5000 or p<>500 or r<>4500 then
   raise exception 'Community Sablon payroll sync mismatch: qty %, gross %, paid %, remaining %',q,g,p,r;
 end if;
end $$;
reset role;

-- Invoice snapshot is created once for the project; payments may be partial but cannot exceed total.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
select public.community_create_invoice(current_setting('test.community_project_id')::uuid,null) as invoice_id \gset
select set_config('test.community_invoice_id', :'invoice_id', false);
select public.community_record_invoice_payment(current_setting('test.community_invoice_id')::uuid,current_date,'Pembayar CI',200000,'TRANSFER','DP pertama');
do $test$ begin
  begin
    perform public.community_record_invoice_payment(current_setting('test.community_invoice_id')::uuid,current_date,'Pembayar CI',800000,'TRANSFER','Pembayaran berlebih');
    raise exception 'Community overpayment was accepted';
  exception when others then
    if sqlerrm='Community overpayment was accepted' then raise; end if;
  end;
end $test$;
select public.community_record_invoice_payment(current_setting('test.community_invoice_id')::uuid,current_date,'Pembayar CI',700000,'TRANSFER','Pelunasan');
do $test$ declare v text; n integer;
begin
 begin
   update public.community_projects set billing_mode='DEPOSIT'
   where project_id=current_setting('test.community_project_id')::uuid;
   raise exception 'Billing mode changed after invoice issuance';
 exception when others then
   if sqlerrm='Billing mode changed after invoice issuance' then raise; end if;
 end;
 select status into v from public.community_invoices where invoice_id=current_setting('test.community_invoice_id')::uuid;
 select count(*) into n from public.community_invoice_payments where invoice_id=current_setting('test.community_invoice_id')::uuid;
 if v<>'PAID' or n<>2 then raise exception 'Community invoice partial payment settlement failed'; end if;
 begin
   perform public.community_create_invoice(current_setting('test.community_project_id')::uuid,null);
   raise exception 'Duplicate Community project invoice was accepted';
 exception when others then
   if sqlerrm='Duplicate Community project invoice was accepted' then raise; end if;
 end;
end $test$;
reset role;

-- Production can read operational progress but cannot read wage snapshots or assign workers.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false);
do $$ declare n integer; raw_assign integer; raw_done integer; work_rows integer;
begin
 select count(*) into n from public.community_projects
 where project_id=current_setting('test.community_project_id')::uuid;
 if n<>1 then raise exception 'Production role cannot read Community Order project'; end if;
 select count(*) into work_rows from public.v_community_batch_work_detail;
 if work_rows<>2 then raise exception 'Production role cannot read operational work detail'; end if;
 select count(*) into raw_assign from public.community_batch_worker_assignments;
 select count(*) into raw_done from public.community_piecework_completions;
 if raw_assign<>0 or raw_done<>0 then raise exception 'Production role can read wage-sensitive raw records'; end if;
 if (select count(*) from public.v_community_piecework_payroll_detail)<>0 then raise exception 'Production role can read Community payroll detail view'; end if;
 begin
   perform public.community_sync_sablon_payroll('PERIOD-1');
   raise exception 'Production role was allowed to sync payroll';
 exception when others then
   if sqlerrm='Production role was allowed to sync payroll' then raise; end if;
   if position('Hanya Owner' in sqlerrm)=0 then raise; end if;
 end;
 begin
   insert into public.community_projects(project_name,customer_name)
   values ('Tidak boleh','Produksi');
   raise exception 'Production role was allowed to create a Community Order project';
 exception when insufficient_privilege then null;
 end;
 begin
   perform public.community_assign_worker(current_setting('test.community_allocation_id')::uuid,'TAILOR-2','Jahit',1,'Tidak boleh');
   raise exception 'Production role was allowed to assign workers';
 exception when others then
   if sqlerrm='Production role was allowed to assign workers' then raise; end if;
   if position('Owner/CS' in sqlerrm)=0 then raise; end if;
 end;
end $$;
reset role;

-- CS can see operational progress but cannot read wage snapshots or report completion.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
do $$ declare raw_assign integer; raw_done integer; work_rows integer;
begin
 select count(*) into work_rows from public.v_community_batch_work_detail;
 if work_rows<>2 then raise exception 'CS cannot read operational work detail'; end if;
 select count(*) into raw_assign from public.community_batch_worker_assignments;
 select count(*) into raw_done from public.community_piecework_completions;
 if raw_assign<>0 or raw_done<>0 then raise exception 'CS can read wage-sensitive raw records'; end if;
 if (select count(*) from public.v_community_piecework_payroll_detail)<>0 then raise exception 'CS can read Community payroll detail view'; end if;
 begin
   perform public.community_sync_sablon_payroll('PERIOD-1');
   raise exception 'CS was allowed to sync payroll';
 exception when others then
   if sqlerrm='CS was allowed to sync payroll' then raise; end if;
   if position('Hanya Owner' in sqlerrm)=0 then raise; end if;
 end;
 begin
   perform public.community_report_completion(
     current_setting('test.community_jahit_assignment')::uuid,1,current_date,
     '10000000-0000-0000-0000-000000000005'::uuid,'CS tidak boleh melaporkan'
   );
   raise exception 'CS was allowed to report production completion';
 exception when others then
   if sqlerrm='CS was allowed to report production completion' then raise; end if;
   if position('Owner/Produksi' in sqlerrm)=0 then raise; end if;
 end;
end $$;
reset role;

-- Revision history is append-only: application roles lack mutation grants.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
do $revision_guard$ begin
  begin
    update public.community_deposit_revisions set reason='tampered'
    where deposit_item_id=current_setting('test.community_item_id')::uuid;
    raise exception 'Community revision UPDATE was accepted for authenticated role';
  exception when insufficient_privilege then null;
  end;
  begin
    delete from public.community_deposit_revisions
    where deposit_item_id=current_setting('test.community_item_id')::uuid;
    raise exception 'Community revision DELETE was accepted for authenticated role';
  exception when insufficient_privilege then null;
  end;
end $revision_guard$;
reset role;

-- The trigger is a second safety layer, including for table-owner level writes.
do $revision_guard$ begin
  begin
    update public.community_deposit_revisions set reason='tampered'
    where deposit_item_id=current_setting('test.community_item_id')::uuid;
    raise exception 'Community revision UPDATE bypassed immutability trigger';
  exception when sqlstate '55000' then null;
  end;
  begin
    delete from public.community_deposit_revisions
    where deposit_item_id=current_setting('test.community_item_id')::uuid;
    raise exception 'Community revision DELETE bypassed immutability trigger';
  exception when sqlstate '55000' then null;
  end;
end $revision_guard$;

do $revision_guard$ declare n integer;
begin
 select count(*) into n from public.community_deposit_revisions
 where deposit_item_id=current_setting('test.community_item_id')::uuid
   and reason='Tambahan pesanan' and old_quantity=10 and new_quantity=12;
 if n<>1 then raise exception 'Community revision history was mutable'; end if;
end $revision_guard$;

-- Owner can inspect detailed Community Order payroll rows for Jahit and Sablon.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
do $community_payroll_detail$ declare n integer; j numeric; s numeric;
begin
 select count(*),sum(amount) filter(where division='Jahit'),sum(amount) filter(where division='Sablon')
 into n,j,s from public.v_community_piecework_payroll_detail
 where period_id='PERIOD-1';
 if n<>2 or j<>9000 or s<>4000 then
   raise exception 'Community payroll detail view mismatch: rows %, Jahit %, Sablon %',n,j,s;
 end if;
end $community_payroll_detail$;
reset role;

-- Definer views must remain tenant-scoped even though they bypass base-table RLS.
insert into public.tenants(tenant_id,business_name,slug,status)
values ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','Tenant Kedua Community CI','tenant-kedua-community-ci','active');
update public.users set tenant_id='bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'
where auth_user_id='00000000-0000-0000-0000-000000000002';
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
do $community_work_tenant$
declare n integer;
begin
 select count(*) into n from public.v_community_batch_work_detail
 where project_id=current_setting('test.community_project_id')::uuid;
 if n<>0 then raise exception 'Community work detail view leaked across tenants'; end if;
end $community_work_tenant$;
reset role;
update public.users set tenant_id='bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'
where auth_user_id='00000000-0000-0000-0000-000000000001';
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
do $community_payroll_tenant$
declare n integer;
begin
 select count(*) into n from public.v_community_piecework_payroll_detail
 where project_id=current_setting('test.community_project_id')::uuid;
 if n<>0 then raise exception 'Community payroll detail view leaked across tenants'; end if;
end $community_payroll_tenant$;
reset role;
update public.users set tenant_id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
where auth_user_id in ('00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000002');
update public.users set tenant_id='bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'
where auth_user_id='00000000-0000-0000-0000-000000000003';

-- SECURITY DEFINER RPCs must also reject foreign-tenant IDs, not merely rely on RLS.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
do $community_rpc_tenant$
begin
  begin
    perform public.community_assign_worker(current_setting('test.community_allocation_id')::uuid,'TAILOR-2','Jahit',1,'cross tenant');
    raise exception 'Cross-tenant worker assignment was accepted';
  exception when others then
    if sqlerrm='Cross-tenant worker assignment was accepted' then raise; end if;
  end;
  begin
    perform public.community_create_invoice(current_setting('test.community_project_id')::uuid,null);
    raise exception 'Cross-tenant invoice creation was accepted';
  exception when others then
    if sqlerrm='Cross-tenant invoice creation was accepted' then raise; end if;
  end;
  begin
    perform public.community_record_invoice_payment(current_setting('test.community_invoice_id')::uuid,current_date,'Cross tenant',1,'TRANSFER','');
    raise exception 'Cross-tenant invoice payment was accepted';
  exception when others then
    if sqlerrm='Cross-tenant invoice payment was accepted' then raise; end if;
  end;
end $community_rpc_tenant$;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false);
do $community_rpc_tenant$
begin
  begin
    perform public.community_report_completion(current_setting('test.community_jahit_assignment')::uuid,1,current_date,
      '10000000-0000-0000-0000-000000000099'::uuid,'cross tenant');
    raise exception 'Cross-tenant completion report was accepted';
  exception when others then
    if sqlerrm='Cross-tenant completion report was accepted' then raise; end if;
  end;
end $community_rpc_tenant$;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
do $community_rpc_tenant$
begin
  begin
    perform public.community_sync_sablon_payroll('PERIOD-1');
    raise exception 'Cross-tenant payroll sync was accepted';
  exception when others then
    if sqlerrm='Cross-tenant payroll sync was accepted' then raise; end if;
  end;
end $community_rpc_tenant$;
reset role;
update public.users set tenant_id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
where auth_user_id in ('00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000003');
delete from public.tenants where tenant_id='bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb';

-- Owner alone can close a project.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
select public.community_close_project(current_setting('test.community_project_id')::uuid);
reset role;

-- Keep the Community-only printer fixture out of the later Project Order REST employee selector test.
update public.employees set active=false where employee_id='PRINTER-1';
do $$ begin
 if (select status from public.community_projects
     where project_id=current_setting('test.community_project_id')::uuid)<>'CLOSED' then
   raise exception 'Owner project close failed';
 end if;
end $$;
\echo 'Community Order persistence tests passed'
