\set ON_ERROR_STOP on
-- Isolated single-business CI only. Never point this at Supabase Production.
\ir ../fixtures/onpoint_core.sql

insert into auth.users(id,aud,role)
values
 ('00000000-0000-0000-0000-000000000001','authenticated','authenticated'),
 ('00000000-0000-0000-0000-000000000002','authenticated','authenticated'),
 ('00000000-0000-0000-0000-000000000003','authenticated','authenticated')
on conflict (id) do nothing;

insert into public.users(auth_user_id,role,active)
values
 ('00000000-0000-0000-0000-000000000001','owner',true),
 ('00000000-0000-0000-0000-000000000002','cs',true),
 ('00000000-0000-0000-0000-000000000003','produksi',true);

insert into public.orders(order_id) values ('LEGACY-REGULAR');
insert into public.employees(employee_id,name,division,active,rate_per_piece)
values
 ('TAILOR-1','Penjahit CI','Jahit',true,4000),
 ('PRINTER-1','Penyablon CI','Sablon',true,2000);
insert into public.payroll_periods(period_id,status,start_date,end_date)
values ('PERIOD-1','OPEN',current_date - 1,current_date + 1);

-- Apply the same consolidated, tenant-free package prepared for Production review.
\ir ../../../supabase/deployment/single_business_apply.sql
\ir ../../../supabase/migrations/20261213130000_onpoint_core_role_access_hardening.sql
\ir ../../../supabase/migrations/20261213140000_payroll_visibility_separation.sql
\ir ../../../supabase/migrations/20261213150000_community_finance_reporting.sql

-- The database must not require tenant infrastructure.
do $assert_single_business$
begin
  if to_regclass('public.tenants') is not null
     or exists (select 1 from information_schema.columns where table_schema='public' and column_name='tenant_id')
     or to_regprocedure('public.app_current_tenant_id()') is not null
     or to_regprocedure('public.enforce_row_tenant_id()') is not null then
    raise exception 'FAIL: single-business database contains tenant infrastructure';
  end if;
  if (select count(*) from public.users where active and role in ('owner','cs','produksi')) <> 3 then
    raise exception 'FAIL: expected active Owner, CS, and Produksi role mappings';
  end if;
end
$assert_single_business$;

-- Verified role mapping works without a tenant_id on public.users.
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
do $assert_roles$
begin
  if public.onpoint_project_current_role()<>'owner'
     or public.onpoint_piecework_current_role()<>'owner'
     or public.community_current_role()<>'owner' then
    raise exception 'FAIL: Owner role helpers do not resolve';
  end if;
end
$assert_roles$;

-- CS can create a Project Order atomically, including its first DP and customer.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
select public.save_project_order_atomic(
  '{"order_id":"PRJ-SINGLE-OK","order_type":"PROJECT","customer":"UJI SINGLE BUSINESS","phone":"080000000002","sablon":"Jersey","kain":"Polyester","deadline":"2026-12-31","dp":50000,"status":"Desain Pending","design_status":"Belum desain","total_qty":100,"total_price":500000}'::jsonb,
  '[{"id":"PRJ-SINGLE-PROD","name":"Jersey Uji","fabric":"Polyester","printMethod":"Sublim","color":"Hitam","specifications":"single business test","qtyTotal":100,"unitPrice":5000,"subtotal":500000,"sizes":[{"id":"PRJ-SINGLE-SIZE","category":"Dewasa","size":"L","sleeve":"Pendek","qty":100,"price":5000,"bonus":false}]}]'::jsonb,
  '{"payment_id":"PRJ-SINGLE-DP","order_id":"PRJ-SINGLE-OK","date":"2026-12-13","amount":50000,"method":"Transfer","note":"DP awal","payer_name":"UJI SINGLE BUSINESS","payment_type":"DP Awal","created_by":"CI"}'::jsonb,
  '{"customer_id":"CUS-SINGLE-OK","name":"UJI SINGLE BUSINESS","phone":"080000000002","notes":""}'::jsonb
);
reset role;

do $assert_project$
begin
  if (select count(*) from public.orders where order_id='PRJ-SINGLE-OK' and order_type='PROJECT')<>1
     or (select count(*) from public.project_order_products where product_id='PRJ-SINGLE-PROD')<>1
     or (select count(*) from public.project_order_product_sizes where product_size_id='PRJ-SINGLE-SIZE')<>1
     or (select count(*) from public.payments where payment_id='PRJ-SINGLE-DP' and amount=50000)<>1
     or (select count(*) from public.customers where customer_id='CUS-SINGLE-OK')<>1 then
    raise exception 'FAIL: atomic Project Order persistence';
  end if;
end
$assert_project$;

-- CS can manage Community Order deposits and batches without tenant context.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
insert into public.community_projects(project_name,customer_name,customer_phone)
values ('Project Single Business CI','Pelanggan CI','08123456789')
returning project_id \gset
select public.community_add_deposit(
  :'project_id'::uuid,current_date,'Jersey','Dryfit','M',10,75000,'Sablon Plastisol'
) as deposit_item_id \gset
select public.community_create_batch(
  :'project_id'::uuid,current_date,
  jsonb_build_array(jsonb_build_object('deposit_item_id',:'deposit_item_id'::uuid,'quantity',10))
) as batch_id \gset
select allocation_id::text as allocation_id
from public.community_batch_allocations
where batch_id=:'batch_id'::uuid \gset

-- Owner maintains the two piecework rates.
reset role;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
set role authenticated;
insert into public.production_piecework_rates(rate_id,application_type,division,rate_per_piece,active)
values ('SINGLE-JAHIT','Sablon Plastisol','Jahit',4000,true),
       ('SINGLE-SABLON','Sablon Plastisol','Sablon',2000,true)
on conflict (application_type,division) do update
set rate_per_piece=excluded.rate_per_piece,active=true;

-- CS allocates the sewing and printing work to the correct divisions.
reset role;
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
select public.community_assign_worker(:'allocation_id'::uuid,'TAILOR-1','Jahit',10,'Jahit CI') as jahit_assignment \gset
select public.community_assign_worker(:'allocation_id'::uuid,'PRINTER-1','Sablon',10,'Sablon CI') as sablon_assignment \gset
reset role;

-- Produksi can report both stages; payroll values are derived from Owner-managed rates.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false);
select public.community_report_completion(
  :'jahit_assignment'::uuid,10,current_date,
  '10000000-0000-0000-0000-000000000001'::uuid,'Jahit 10 pcs'
);
select public.community_report_completion(
  :'sablon_assignment'::uuid,10,current_date,
  '10000000-0000-0000-0000-000000000002'::uuid,'Sablon 10 pcs'
);
do $assert_produksi_views$
begin
  if (select count(*) from public.v_community_batch_work_detail)<>2 then
    raise exception 'FAIL: Produksi cannot read the operational batch detail';
  end if;
  if (select count(*) from public.v_community_piecework_payroll_detail)<>0 then
    raise exception 'FAIL: Produksi must not read payroll rates or amounts';
  end if;
end
$assert_produksi_views$;
reset role;

-- Owner sees the payroll detail and may sync the Sablon contribution once.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
do $assert_owner_payroll$
begin
  if (select count(*) from public.v_onpoint_piecework_payroll_sources where source_type='COMMUNITY_ORDER')<>2
     or (select sum(amount) from public.v_onpoint_piecework_payroll_sources where source_type='COMMUNITY_ORDER')<>60000
     or (select count(*) from public.v_community_piecework_payroll_detail)<>2 then
    raise exception 'FAIL: Owner payroll source/detail totals are incorrect';
  end if;
  if public.community_sync_sablon_payroll('PERIOD-1')<>1 then
    raise exception 'FAIL: Community Sablon payroll sync did not return one employee';
  end if;
  if (select count(*) from public.payroll_items where period_id='PERIOD-1' and employee_id='PRINTER-1' and gross_amount=20000)<>1 then
    raise exception 'FAIL: Sablon payroll amount was not synchronized correctly';
  end if;
end
$assert_owner_payroll$;
reset role;

-- Owner creates a Community Order invoice and records its first payment.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
select public.community_create_invoice(:'project_id'::uuid,null) as ci_invoice_id \gset
select public.community_record_invoice_payment(:'ci_invoice_id'::uuid,current_date,'Pelanggan CI',100000,'TRANSFER','Finance CI');
select set_config('test.community_invoice_id', :'ci_invoice_id', false);
do $assert_community_finance_owner$
begin
  if (select count(*) from public.v_community_finance_transactions where transaction_type='INVOICE' and invoice_id=current_setting('test.community_invoice_id')::uuid)<>1
     or (select count(*) from public.v_community_finance_transactions where transaction_type='PAYMENT' and invoice_id=current_setting('test.community_invoice_id')::uuid)<>1
     or (select sum(amount) from public.v_community_finance_transactions where transaction_type='PAYMENT' and invoice_id=current_setting('test.community_invoice_id')::uuid)<>100000 then
    raise exception 'FAIL: Owner Community finance reporting rows are incorrect';
  end if;
end
$assert_community_finance_owner$;
reset role;

-- CS may see Community billing transactions, while Produksi must receive none.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
do $assert_community_finance_cs$
begin
  if (select count(*) from public.v_community_finance_transactions where transaction_type='INVOICE')<>1
     or (select count(*) from public.v_community_finance_transactions where transaction_type='PAYMENT')<>1 then
    raise exception 'FAIL: CS Community finance read is missing';
  end if;
end
$assert_community_finance_cs$;
reset role;

set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false);
do $assert_community_finance_produksi$
begin
  if (select count(*) from public.v_community_finance_transactions)<>0 then
    raise exception 'FAIL: Produksi must not read Community invoice or payment amounts';
  end if;
end
$assert_community_finance_produksi$;
reset role;

-- CS sees zero Owner-only payroll rows. Anonymous clients cannot call writes.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
do $assert_cs_payroll$
begin
  if (select count(*) from public.v_community_piecework_payroll_detail)<>0 then
    raise exception 'FAIL: CS must not read Owner-only payroll detail';
  end if;
end
$assert_cs_payroll$;
reset role;

do $assert_grants$
begin
  if has_function_privilege('anon','public.community_report_completion(uuid,integer,date,uuid,text)','EXECUTE')
     or has_function_privilege('anon','public.community_get_piecework_payroll_detail()','EXECUTE')
     or has_function_privilege('anon','public.save_project_order_atomic(jsonb,jsonb,jsonb,jsonb)','EXECUTE') then
    raise exception 'FAIL: anonymous role has access to a protected feature RPC';
  end if;
  if has_function_privilege('authenticated','public.community_report_completion(uuid,integer,date,uuid,text)','EXECUTE') is not true then
    raise exception 'FAIL: authenticated Produksi cannot call completion RPC';
  end if;
end
$assert_grants$;


-- Core role-gate regression: the three mapped accounts retain intended data access,
-- while payroll masters are Owner-only and unmapped Auth users see no business rows.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
do $assert_owner_core_access$
begin
  if public.onpoint_piecework_current_role()<>'owner'
     or (select count(*) from public.employees)<>2
     or (select count(*) from public.payroll_items)<>1
     or (select count(*) from public.orders)<>2 then
    raise exception 'FAIL: Owner core access changed after role hardening';
  end if;
end
$assert_owner_core_access$;
reset role;

set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
do $assert_cs_core_access$
begin
  if public.onpoint_piecework_current_role()<>'cs'
     or (select count(*) from public.employees)<>0
     or (select count(*) from public.v_project_sewing_active_employees)<>2
     or (select count(*) from public.payroll_items)<>0
     or (select count(*) from public.orders)<>2 then
    raise exception 'FAIL: CS core access boundary is incorrect';
  end if;
end
$assert_cs_core_access$;
reset role;

set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false);
do $assert_produksi_core_access$
begin
  if public.onpoint_piecework_current_role()<>'produksi'
     or (select count(*) from public.employees)<>0
     or (select count(*) from public.v_project_sewing_active_employees)<>2
     or (select count(*) from public.payroll_items)<>0
     or (select count(*) from public.payroll_periods)<>1
     or (select count(*) from public.orders)<>2 then
    raise exception 'FAIL: Produksi core access boundary is incorrect';
  end if;
end
$assert_produksi_core_access$;
reset role;

set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000099',false);
do $assert_unmapped_core_access$
begin
  if public.onpoint_piecework_current_role() is not null
     or (select count(*) from public.orders)<>0
     or (select count(*) from public.customers)<>0 then
    raise exception 'FAIL: unmapped Auth user can read ONPOINT core data';
  end if;
end
$assert_unmapped_core_access$;
reset role;

-- Seed rate-bearing records before role-scoped payroll visibility is asserted.
insert into public.sewing_rate_catalog(rate_id,product_category,component_type,component_name,rate_per_piece)
values('SR-CI-JERSEY','Jersey','Atasan','Atasan Jersey',4500);
insert into public.project_order_sewing_components(component_id,product_id,component_name,component_type,paid_qty,bonus_qty,rate_id,rate_snapshot)
values('COMP-CI-JERSEY','PRJ-SINGLE-PROD','Atasan Jersey','Atasan',100,5,'SR-CI-JERSEY',4500);
insert into public.production_piecework_rates(rate_id,application_type,division,rate_per_piece,active)
values('RATE-CI-JERSEY','Jersey','Jahit',4500,true);

-- Produksi sees work quantities and rate availability, never the rate value or amount.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false);
do $assert_produksi_payroll_privacy$
begin
  if (select count(*) from public.production_piecework_rates)<>0
     or (select count(*) from public.production_piecework_completions)<>0
     or (select count(*) from public.sewing_rate_catalog)<>0
     or (select count(*) from public.project_order_sewing_components)<>0 then
    raise exception 'FAIL: Produksi can directly read payroll rates or rate snapshots';
  end if;
  if (select count(*) from public.v_production_piecework_rate_options where application_type='Jersey' and division='Jahit')<>1
     or (select count(*) from public.v_project_sewing_components_worklist where component_id='COMP-CI-JERSEY')<>1 then
    raise exception 'FAIL: safe production work views are incomplete';
  end if;
  if exists(select 1 from information_schema.columns where table_schema='public' and table_name='v_project_sewing_components_worklist' and column_name='rate_snapshot')
     or exists(select 1 from information_schema.columns where table_schema='public' and table_name='v_production_piecework_completion_operational' and column_name in ('rate_per_piece','amount')) then
    raise exception 'FAIL: operational views expose payroll amount columns';
  end if;
end
$assert_produksi_payroll_privacy$;

-- Produksi may submit a completion; the trusted trigger sets the actual Owner rate.
insert into public.production_piecework_completions(
  completion_id,order_id,application_type,division,employee_id,period_id,
  qty_completed,rate_per_piece,completed_at
) values(
  'PC-CI-ROLE-GATE','LEGACY-REGULAR','Jersey','Jahit','TAILOR-1','PERIOD-1',
  2,1,now()
);
do $assert_produksi_piecework_operational_view$
begin
  if (select qty_completed from public.v_production_piecework_completion_operational where completion_id='PC-CI-ROLE-GATE')<>2 then
    raise exception 'FAIL: Produksi cannot read safe completion status';
  end if;
end
$assert_produksi_piecework_operational_view$;
reset role;

-- Owner alone can read the real rate and resulting payroll amount.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
do $assert_owner_payroll_visibility$
begin
  if (select rate_per_piece from public.production_piecework_completions where completion_id='PC-CI-ROLE-GATE')<>4500
     or (select amount from public.production_piecework_completions where completion_id='PC-CI-ROLE-GATE')<>9000
     or (select rate_snapshot from public.project_order_sewing_components where component_id='COMP-CI-JERSEY')<>4500 then
    raise exception 'FAIL: Owner cannot read full payroll rate detail';
  end if;
end
$assert_owner_payroll_visibility$;
reset role;

\echo 'PASS: tenant-free schema, Owner/CS/Produksi roles, Project Order atomic save, Community Order workflow, payroll visibility and RPC grants'
