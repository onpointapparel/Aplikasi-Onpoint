
-- Production-ready category seed and explicit Data API grants.
-- Safe to apply in both Development and Production; seeds only ONPOINT tenants.
revoke all on table public.expense_categories from public, anon;
grant select, insert, update on table public.expense_categories to authenticated;
grant all on table public.expense_categories to service_role;

-- The migration runner uses a privileged database connection. Mark this migration
-- context explicitly so the Owner-only validation trigger allows the seed operation.
select set_config('request.jwt.claim.role','service_role',true);

insert into public.expense_categories (tenant_id,category_name,debit_account_id,is_active,created_by)
select t.tenant_id,v.category_name,a.account_id,v.is_active,null
from public.tenants t
cross join (values
 ('Sewa Toko','6100',true),
 ('Listrik dan Utilitas','6200',true),
 ('Transportasi','6300',true),
 ('Pemasaran','6400',true),
 ('Administrasi dan Perlengkapan','6500',true),
 ('Gaji Nonproduksi','6600',true),
 ('Penyusutan','6700',true),
 ('Perbaikan dan Pemeliharaan','6800',true),
 ('Pengeluaran Lainnya','6900',true),
 ('Lain-Lain','6900',true),
 ('Bunga dan Biaya Bank','8100',true),
 ('Pembelian Bahan Baku','1310',true),
 ('Pembelian Mesin dan Peralatan','1510',true),
 ('Konsumsi','6500',true),
 ('Operasional','6500',true),
 ('Biaya Produksi Pembuatan Kaos','1320',false),
 ('Biaya Produksi Sablon DTF','1320',false),
 ('Biaya Produksi Sablon Manual','1320',false),
 ('Biaya Produksi Print Press Jersey','1320',false)
) v(category_name,account_code,is_active)
join public.financial_accounts a
  on a.tenant_id=t.tenant_id and a.account_code=v.account_code and a.is_active
where t.slug in ('onpoint-apparel','onpoint-apparel-dev')
on conflict do nothing;

-- Historical expense rows are intentionally not journalized or rewritten here.
-- Their original category text, dates, and amounts remain untouched.
