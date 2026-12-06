\set ON_ERROR_STOP on
-- Isolated local Supabase CI only. Never run against production.
insert into auth.users(id,aud,role)
values
 ('00000000-0000-0000-0000-000000000001','authenticated','authenticated'),
 ('00000000-0000-0000-0000-000000000002','authenticated','authenticated'),
 ('00000000-0000-0000-0000-000000000003','authenticated','authenticated')
on conflict (id) do nothing;

-- CS creates a project and its first deposit through the transactional RPC.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
insert into public.community_projects(project_name,customer_name,customer_phone)
values ('Uji Komunitas','Komunitas CI','08123456789')
returning project_id \gset
select public.community_add_deposit(
 :'project_id'::uuid,current_date,'Jersey','Dryfit','M',10,75000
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
 jsonb_build_array(jsonb_build_object('deposit_item_id',current_setting('test.community_item_id'),'quantity',4)));
do $$ begin
  begin
    perform public.community_create_batch(current_setting('test.community_project_id')::uuid,current_date,
      jsonb_build_array(jsonb_build_object('deposit_item_id',current_setting('test.community_item_id'),'quantity',9)));
    raise exception 'Community over-allocation was accepted';
  exception when others then
    if sqlerrm='Community over-allocation was accepted' then raise; end if;
  end;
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

-- Production can read but cannot create projects.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false);
do $$ declare n integer;
begin
 select count(*) into n from public.community_projects
 where project_id=current_setting('test.community_project_id')::uuid;
 if n<>1 then raise exception 'Production role cannot read Community Order project'; end if;
 begin
   insert into public.community_projects(project_name,customer_name)
   values ('Tidak boleh','Produksi');
   raise exception 'Production role was allowed to create a Community Order project';
 exception when insufficient_privilege then null;
 end;
end $$;
reset role;

-- Revision history is append-only for application roles.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
update public.community_deposit_revisions set reason='tampered'
where deposit_item_id=current_setting('test.community_item_id')::uuid;
do $$ declare n integer;
begin
 select count(*) into n from public.community_deposit_revisions
 where deposit_item_id=current_setting('test.community_item_id')::uuid
   and reason='Tambahan pesanan';
 if n<>1 then raise exception 'Community revision history was mutable'; end if;
end $$;
reset role;

-- Owner alone can close a project.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
select public.community_close_project(current_setting('test.community_project_id')::uuid);
reset role;
do $$ begin
 if (select status from public.community_projects
     where project_id=current_setting('test.community_project_id')::uuid)<>'CLOSED' then
   raise exception 'Owner project close failed';
 end if;
end $$;
\echo 'Community Order persistence tests passed'
