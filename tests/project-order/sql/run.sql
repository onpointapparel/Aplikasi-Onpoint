\set ON_ERROR_STOP on
-- Apply in dependency order against a throwaway PostgreSQL database.
\ir ../fixtures/project_order_core_fixture.sql
insert into public.orders(order_id) values ('LEGACY-REG');
insert into public.users(auth_user_id,role,active) values
 ('00000000-0000-0000-0000-000000000001','owner',true),
 ('00000000-0000-0000-0000-000000000002','cs',true),
 ('00000000-0000-0000-0000-000000000003','produksi',true);
\ir ../../../supabase/migrations/20261204172249_project_order_complete.sql

-- Mirror the pre-existing core role policies in the production schema fixture.
alter table public.orders enable row level security;
alter table public.customers enable row level security;
alter table public.payments enable row level security;
alter table public.employees enable row level security;
alter table public.payroll_periods enable row level security;
alter table public.payroll_items enable row level security;
alter table public.payroll_payments enable row level security;
create policy orders_active_select on public.orders for select to authenticated using (true);
create policy orders_owner_cs_insert on public.orders for insert to authenticated
  with check (public.onpoint_project_current_role() in ('owner','cs'));
create policy orders_active_update on public.orders for update to authenticated
  using (public.onpoint_project_current_role() in ('owner','cs','produksi'))
  with check (public.onpoint_project_current_role() in ('owner','cs','produksi'));
create policy orders_owner_cs_delete on public.orders for delete to authenticated
  using (public.onpoint_project_current_role() in ('owner','cs'));
create policy customers_owner_cs_all on public.customers for all to authenticated
  using (public.onpoint_project_current_role() in ('owner','cs'))
  with check (public.onpoint_project_current_role() in ('owner','cs'));
create policy payments_owner_cs_all on public.payments for all to authenticated
  using (public.onpoint_project_current_role() in ('owner','cs'))
  with check (public.onpoint_project_current_role() in ('owner','cs'));
create policy employees_owner_all on public.employees for all to authenticated
  using (public.onpoint_project_current_role()='owner')
  with check (public.onpoint_project_current_role()='owner');
create policy payroll_periods_owner_all on public.payroll_periods for all to authenticated
  using (public.onpoint_project_current_role()='owner')
  with check (public.onpoint_project_current_role()='owner');
create policy payroll_items_owner_all on public.payroll_items for all to authenticated
  using (public.onpoint_project_current_role()='owner')
  with check (public.onpoint_project_current_role()='owner');
create policy payroll_payments_owner_all on public.payroll_payments for all to authenticated
  using (public.onpoint_project_current_role()='owner')
  with check (public.onpoint_project_current_role()='owner');

\ir ../../../supabase/migrations/20261213110000_project_order_tenant_isolation.sql
\ir ../../../supabase/migrations/20261213139000_project_safe_employee_view.sql
\ir ../../../supabase/migrations/20261213110000_project_order_tenant_isolation.sql
do $legacy_check$
begin
  if (select order_type from public.orders where order_id='LEGACY-REG') <> 'REGULAR' then
    raise exception 'TEST FAILED: legacy order was not preserved as REGULAR';
  end if;
end $legacy_check$;

-- Atomic Project Order persistence: parent/product/size/DP/customer commit together.
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
select public.save_project_order_atomic(
  '{"order_id":"PRJ-ATOMIC-OK","order_type":"PROJECT","customer":"UJI ATOMIC","phone":"080000000001","sablon":"Project Multi Produk","kain":"Multi Bahan","deadline":"2026-12-31","dp":50000,"status":"Desain Pending","design_status":"Belum desain","total_qty":100,"total_price":500000,"created_at":"2026-12-13T00:00:00Z","updated_at":"2026-12-13T00:00:00Z"}'::jsonb,
  '[{"id":"PRJ-ATOMIC-PROD","name":"Jersey Uji","fabric":"Polyester","printMethod":"Sublim","color":"Hitam","specifications":"Uji transaksi","qtyTotal":100,"unitPrice":5000,"subtotal":500000,"sizes":[{"id":"PRJ-ATOMIC-SIZE","category":"Dewasa","size":"L","sleeve":"Pendek","qty":100,"price":5000,"bonus":false}]}]'::jsonb,
  '{"payment_id":"PRJ-ATOMIC-OK-DP-AWAL","order_id":"PRJ-ATOMIC-OK","date":"2026-12-13","amount":50000,"method":"Transfer BCA","note":"DP awal uji atomik","payer_name":"UJI ATOMIC","payment_type":"DP Awal","created_by":"CI"}'::jsonb,
  '{"customer_id":"CUS-ATOMIC-OK","name":"UJI ATOMIC","phone":"080000000001","notes":""}'::jsonb
);
-- Replay the identical payload: stable primary keys must keep all records singular.
select public.save_project_order_atomic(
  '{"order_id":"PRJ-ATOMIC-OK","order_type":"PROJECT","customer":"UJI ATOMIC","phone":"080000000001","sablon":"Project Multi Produk","kain":"Multi Bahan","deadline":"2026-12-31","dp":50000,"status":"Desain Pending","design_status":"Belum desain","total_qty":100,"total_price":500000,"created_at":"2026-12-13T00:00:00Z","updated_at":"2026-12-13T00:00:00Z"}'::jsonb,
  '[{"id":"PRJ-ATOMIC-PROD","name":"Jersey Uji","fabric":"Polyester","printMethod":"Sublim","color":"Hitam","specifications":"Uji transaksi","qtyTotal":100,"unitPrice":5000,"subtotal":500000,"sizes":[{"id":"PRJ-ATOMIC-SIZE","category":"Dewasa","size":"L","sleeve":"Pendek","qty":100,"price":5000,"bonus":false}]}]'::jsonb,
  '{"payment_id":"PRJ-ATOMIC-OK-DP-AWAL","order_id":"PRJ-ATOMIC-OK","date":"2026-12-13","amount":50000,"method":"Transfer BCA","note":"DP awal uji atomik","payer_name":"UJI ATOMIC","payment_type":"DP Awal","created_by":"CI"}'::jsonb,
  '{"customer_id":"CUS-ATOMIC-OK","name":"UJI ATOMIC","phone":"080000000001","notes":""}'::jsonb
);
do $atomic_success$
begin
  if (select count(*) from public.orders where order_id='PRJ-ATOMIC-OK' and order_type='PROJECT') <> 1
     or (select count(*) from public.project_order_products where product_id='PRJ-ATOMIC-PROD') <> 1
     or (select count(*) from public.project_order_product_sizes where product_size_id='PRJ-ATOMIC-SIZE') <> 1
     or (select count(*) from public.payments where payment_id='PRJ-ATOMIC-OK-DP-AWAL' and amount=50000) <> 1
     or (select count(*) from public.customers where customer_id='CUS-ATOMIC-OK') <> 1 then
    raise exception 'TEST FAILED: atomic Project Order did not persist all related records.';
  end if;
end
$atomic_success$;

-- Tenant boundary: a CS profile temporarily assigned to another tenant cannot
-- see this tenant's parent order or product rows. All fixture changes roll back.
insert into public.tenants(tenant_id,business_name,slug,status)
values ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','Tenant Kedua CI','tenant-kedua-ci','active');
update public.users set tenant_id='bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'
where auth_user_id='00000000-0000-0000-0000-000000000002';
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
do $tenant_isolation$
declare order_count integer; product_count integer;
begin
  select count(*) into order_count from public.orders where order_id='PRJ-ATOMIC-OK';
  select count(*) into product_count from public.project_order_products where product_id='PRJ-ATOMIC-PROD';
  if order_count<>0 or product_count<>0 then
    raise exception 'TEST FAILED: cross-tenant data visible (orders %, products %)',order_count,product_count;
  end if;
end
$tenant_isolation$;
reset role;
update public.users set tenant_id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
where auth_user_id='00000000-0000-0000-0000-000000000002';
delete from public.tenants where tenant_id='bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb';
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);

-- Force a product constraint failure after the parent insert; the parent must roll back.
do $atomic_rollback$
begin
  begin
    perform public.save_project_order_atomic(
      '{"order_id":"PRJ-ATOMIC-FAIL","order_type":"PROJECT","customer":"ROLLBACK","total_qty":100,"total_price":100}'::jsonb,
      '[{"id":"PRJ-ATOMIC-FAIL-PROD","name":"Produk Rollback","qtyTotal":100,"unitPrice":1,"subtotal":100,"sizes":[{"id":"PRJ-ATOMIC-FAIL-SIZE","size":"L","qty":100,"price":1,"bonus":false}]}]'::jsonb,
      null,
      null
    );
    raise exception 'TEST FAILED: missing customer unexpectedly succeeded.';
  exception when raise_exception then
    if sqlerrm <> 'Data pelanggan wajib disertakan.' then raise; end if;
  end;
  if exists(select 1 from public.orders where order_id='PRJ-ATOMIC-FAIL')
     or exists(select 1 from public.project_order_products where product_id='PRJ-ATOMIC-FAIL-PROD')
     or exists(select 1 from public.project_order_product_sizes where product_size_id='PRJ-ATOMIC-FAIL-SIZE')
     or exists(select 1 from public.customers where customer_id='CUS-ATOMIC-FAIL') then
    raise exception 'TEST FAILED: failed Project Order left partial records behind.';
  end if;
end
$atomic_rollback$;

-- CS may create Project Orders; Produksi must be denied by the server-side role gate.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
select public.save_project_order_atomic(
  '{"order_id":"PRJ-ATOMIC-CS","order_type":"PROJECT","customer":"UJI CS","total_qty":100,"total_price":100}'::jsonb,
  '[{"id":"PRJ-ATOMIC-CS-PROD","name":"Kaos CS","qtyTotal":100,"unitPrice":1,"subtotal":100,"sizes":[{"id":"PRJ-ATOMIC-CS-SIZE","size":"L","qty":100,"price":1,"bonus":false}]}]'::jsonb,
  null,
  '{"customer_id":"CUS-ATOMIC-CS","name":"UJI CS"}'::jsonb
);
reset role;

set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false);
do $production_denied$
begin
  begin
    perform public.save_project_order_atomic(null,null,null,null);
    raise exception 'TEST FAILED: Produksi unexpectedly created a Project Order.';
  exception when raise_exception then
    if sqlerrm = 'TEST FAILED: Produksi unexpectedly created a Project Order.' then raise; end if;
    if sqlerrm not like 'Akses ditolak:%' then raise; end if;
  end;
end
$production_denied$;
reset role;

-- Seed minimum trusted masters.
insert into public.employees(employee_id,name,division) values
 ('TAILOR-1','Penjahit Satu','Jahit'), ('TAILOR-2','Penjahit Dua','Jahit');
insert into public.payroll_periods(period_id,status,start_date,end_date)
values ('PERIOD-1','OPEN',current_date-1,current_date+1);
insert into public.orders(order_id,order_type) values ('REG-1','REGULAR'),('PRJ-1','PROJECT');

insert into public.project_order_products(product_id,order_id,product_name,qty_total)
values ('PROD-1','PRJ-1','Jersey Set',10);
insert into public.sewing_rate_catalog(rate_id,product_category,component_type,component_name,rate_per_piece)
values ('RATE-TOP','Jersey','Atasan','Atasan Jersey',4000);

-- RLS: CS may read the catalog but cannot maintain tariff values.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
do $$ declare n integer;
begin
  select count(*) into n from public.v_project_sewing_active_employees;
  if n <> 2 then raise exception 'TEST FAILED: CS cannot read the limited active employee directory'; end if;
end $$;
do $$ begin
  begin
    insert into public.sewing_rate_catalog(rate_id,product_category,component_type,component_name,rate_per_piece)
    values ('RATE-CS-BLOCK','Jersey','Atasan','Tarif tidak sah',1);
    raise exception 'TEST FAILED: CS was allowed to create a sewing tariff';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

insert into public.project_order_sewing_components(component_id,product_id,component_name,component_type,paid_qty,bonus_qty,rate_id,rate_snapshot)
values ('COMP-1','PROD-1','Atasan Jersey','Atasan',9,1,'RATE-TOP',4000);

-- CS cannot forge a snapshot or mark a component as an Owner override.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
update public.project_order_sewing_components
set rate_snapshot=1
where component_id='COMP-1';
do $rate_test$ declare v numeric;
begin
  select rate_snapshot into v from public.project_order_sewing_components where component_id='COMP-1';
  if v <> 4000 then raise exception 'TEST FAILED: CS changed the trusted catalog rate snapshot'; end if;
end $rate_test$;
do $rate_test$ begin
  begin
    update public.project_order_sewing_components
    set rate_source='OWNER_OVERRIDE', rate_snapshot=1
    where component_id='COMP-1';
    raise exception 'TEST FAILED: CS was allowed to set an Owner rate override';
  exception when insufficient_privilege then null;
  end;
end $rate_test$;
reset role;

-- Owner may explicitly override a component rate; the override is snapshotted.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
insert into public.project_order_sewing_components(
  component_id,product_id,component_name,component_type,paid_qty,bonus_qty,
  rate_id,rate_snapshot,rate_source
) values ('COMP-OWNER-OVERRIDE','PROD-1','Owner override check','Atasan',1,0,'RATE-TOP',4500,'OWNER_OVERRIDE');
reset role;
do $rate_test$ declare v numeric; src text;
begin
  select rate_snapshot,rate_source into v,src
  from public.project_order_sewing_components
  where component_id='COMP-OWNER-OVERRIDE';
  if v <> 4500 or src <> 'OWNER_OVERRIDE' then
    raise exception 'TEST FAILED: Owner override was not stored as an audited snapshot';
  end if;
end $rate_test$;

-- Updating the catalog must not rewrite the component's stored rate snapshot.
update public.sewing_rate_catalog set rate_per_piece=5000 where rate_id='RATE-TOP';
insert into public.project_order_sewing_assignments(assignment_id,component_id,employee_id,assigned_qty)
values ('ASG-1','COMP-1','TAILOR-1',6),('ASG-2','COMP-1','TAILOR-2',4);

-- Assignment guard: cannot allocate more than 10 target pieces.
do $$ begin
  begin
    insert into public.project_order_sewing_assignments(assignment_id,component_id,employee_id,assigned_qty)
    values ('ASG-OVER','COMP-1','TAILOR-1',1);
    raise exception 'TEST FAILED: assignment over-allocation accepted';
  exception when others then
    if sqlerrm = 'TEST FAILED: assignment over-allocation accepted' then raise; end if;
  end;
end $$;

-- Produksi is allowed to report partial completion; payroll source is created by trusted trigger.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false);
insert into public.project_order_sewing_completions(completion_id,assignment_id,completed_qty,completed_at)
values ('DONE-1','ASG-1',3,now());
reset role;
-- Partial completion allowed; over-completion must fail.
do $$ begin
  begin
    insert into public.project_order_sewing_completions(completion_id,assignment_id,completed_qty,completed_at)
    values ('DONE-OVER','ASG-1',4,now());
    raise exception 'TEST FAILED: completion over-allocation accepted';
  exception when others then
    if sqlerrm = 'TEST FAILED: completion over-allocation accepted' then raise; end if;
  end;
end $$;

-- Completion trigger must create its payroll source exactly once.
do $$ declare n integer; gross numeric;
begin
 select count(*),sum(amount) into n,gross
 from public.project_order_payroll_sources where completion_id='DONE-1';
 if n <> 1 or gross <> 12000 then
   raise exception 'TEST FAILED: completion did not create one payroll source (rows %, gross %)',n,gross;
 end if;
end $$;

-- Overlapping OPEN periods must not be guessed by the completion trigger.
insert into public.payroll_periods(period_id,status,start_date,end_date)
values ('PERIOD-OVERLAP','OPEN',current_date-1,current_date+1);
do $$ begin
  begin
    insert into public.project_order_sewing_completions(completion_id,assignment_id,completed_qty,completed_at)
    values ('DONE-AMBIGUOUS','ASG-1',1,now());
    raise exception 'TEST FAILED: overlapping open payroll periods were accepted';
  exception when others then
    if sqlerrm = 'TEST FAILED: overlapping open payroll periods were accepted' then raise; end if;
  end;
end $$;
delete from public.payroll_periods where period_id='PERIOD-OVERLAP';

-- Unique completion source prevents duplicate payroll.
do $$ begin
  begin
    insert into public.project_order_payroll_sources(
      payroll_source_id,completion_id,period_id,employee_id,division,qty,rate_per_piece,amount
    ) values ('SRC-DUP','DONE-1','PERIOD-1','TAILOR-1','Jahit',3,4000,12000);
    raise exception 'TEST FAILED: duplicate completion source accepted';
  exception when unique_violation then null;
  end;
end $$;

-- Generic piecework ledger accepts regular orders only.
insert into public.production_piecework_rates(rate_id,application_type,division,rate_per_piece)
values ('GEN-JAHIT','Jersey','Jahit',2500);
insert into public.production_piecework_completions(
 completion_id,order_id,application_type,division,employee_id,period_id,qty_completed,rate_per_piece,completed_at
) values ('REG-DONE','REG-1','Jersey','Jahit','TAILOR-1','PERIOD-1',2,1,now());
do $$ begin
  begin
    insert into public.production_piecework_completions(
      completion_id,order_id,application_type,division,employee_id,period_id,qty_completed,rate_per_piece,completed_at
    ) values ('PROJECT-LEDGER-BLOCK','PRJ-1','Jersey','Jahit','TAILOR-1','PERIOD-1',2,1,now());
    raise exception 'TEST FAILED: project order accepted in generic ledger';
  exception when others then
    if sqlerrm = 'TEST FAILED: project order accepted in generic ledger' then raise; end if;
  end;
end $$;

-- Unified view must contain one regular + one project source, not duplicates.
do $$ declare n integer; total numeric;
begin
 select count(*),sum(amount) into n,total from public.v_onpoint_piecework_payroll_sources
 where period_id='PERIOD-1' and employee_id='TAILOR-1';
 if n <> 2 then raise exception 'TEST FAILED: expected 2 unified source rows, got %',n; end if;
 if total <> 17000 then raise exception 'TEST FAILED: expected gross 17000, got %',total; end if;
end $$;


-- Reapply the migration drafts to confirm the DDL is safe to rerun.
\ir ../../../supabase/migrations/20261204172249_project_order_complete.sql

do $$ declare n integer;
begin
 select count(*) into n from public.project_order_payroll_sources where completion_id='DONE-1';
 if n <> 1 then raise exception 'TEST FAILED: reapplying drafts duplicated or removed payroll source'; end if;
end $$;

-- Payroll aggregation scenarios: multiple tailors and partial completion batches.
-- Tailor 1 completes the same assignment in two separate batches (3 + 2).
insert into public.project_order_sewing_completions(completion_id,assignment_id,completed_qty,completed_at)
values ('DONE-1B','ASG-1',2,now());
-- Tailor 2 completes their own assignment in one batch (4).
insert into public.project_order_sewing_completions(completion_id,assignment_id,completed_qty,completed_at)
values ('DONE-2','ASG-2',4,now());

-- A second regular-order completion for Tailor 2 confirms both source types
-- can contribute to the same employee/period payroll summary.
insert into public.production_piecework_completions(
 completion_id,order_id,application_type,division,employee_id,period_id,qty_completed,rate_per_piece,completed_at
) values ('REG-DONE-2','REG-1','Jersey','Jahit','TAILOR-2','PERIOD-1',1,1,now());

do $$ declare n integer; q bigint; gross numeric;
begin
 select count(*),sum(qty),sum(amount) into n,q,gross
 from public.v_onpoint_piecework_payroll_sources
 where period_id='PERIOD-1' and employee_id='TAILOR-1';
 if n <> 3 or q <> 7 or gross <> 25000 then
   raise exception 'TEST FAILED: Tailor 1 combined partial payroll mismatch (rows %, qty %, gross %)',n,q,gross;
 end if;

 select count(*),sum(qty),sum(amount) into n,q,gross
 from public.v_onpoint_piecework_payroll_sources
 where period_id='PERIOD-1' and employee_id='TAILOR-2';
 if n <> 2 or q <> 5 or gross <> 18500 then
   raise exception 'TEST FAILED: Tailor 2 combined payroll mismatch (rows %, qty %, gross %)',n,q,gross;
 end if;
end $$;

-- The summary must retain source provenance while grouping each employee
-- into the same shared payroll period.
do $$ declare n integer; regular_n integer; project_n integer;
begin
 select count(*) into n
 from public.v_onpoint_piecework_payroll_summary
 where period_id='PERIOD-1' and division='Jahit';
 select count(*) into regular_n
 from public.v_onpoint_piecework_payroll_summary
 where period_id='PERIOD-1' and division='Jahit' and source_type='REGULAR_PIECEWORK';
 select count(*) into project_n
 from public.v_onpoint_piecework_payroll_summary
 where period_id='PERIOD-1' and division='Jahit' and source_type='PROJECT_ORDER';
 if n <> 4 or regular_n <> 2 or project_n <> 2 then
   raise exception 'TEST FAILED: shared period summary lost source type or employee separation';
 end if;
end $$;

