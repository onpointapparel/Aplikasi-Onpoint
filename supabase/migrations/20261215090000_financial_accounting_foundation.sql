-- ONPOINT financial accounting foundation.
-- Opening balances will be entered separately as of 2026-12-31.
-- No historical operational data is modified by this migration.

begin;

create table if not exists public.financial_accounts (
  account_id uuid primary key default gen_random_uuid(),
  account_code text not null unique,
  account_name text not null,
  account_type text not null check (
    account_type in ('asset','liability','equity','revenue','cogs','expense','other_income','other_expense')
  ),
  normal_balance text not null check (normal_balance in ('debit','credit')),
  parent_code text references public.financial_accounts(account_code) on update cascade on delete restrict,
  is_system boolean not null default false,
  is_active boolean not null default true,
  description text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.financial_journals (
  journal_id uuid primary key default gen_random_uuid(),
  journal_number text not null unique,
  journal_date date not null,
  description text not null,
  source_type text not null default 'manual' check (
    source_type in ('manual','opening_balance','order_revenue','customer_payment','expense','payroll','inventory','fixed_asset','adjustment','reversal')
  ),
  source_id text,
  status text not null default 'draft' check (status in ('draft','posted','void')),
  posted_at timestamptz,
  posted_by uuid references auth.users(id) on delete set null,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  voided_at timestamptz,
  void_reason text,
  constraint financial_journals_posted_metadata_check
    check ((status <> 'posted') or (posted_at is not null))
);

create unique index if not exists financial_journals_source_unique
  on public.financial_journals(source_type, source_id)
  where source_id is not null and status <> 'void';

create index if not exists financial_journals_date_status_idx
  on public.financial_journals(journal_date, status);

create table if not exists public.financial_journal_lines (
  line_id uuid primary key default gen_random_uuid(),
  journal_id uuid not null references public.financial_journals(journal_id) on delete restrict,
  line_number integer not null,
  account_id uuid not null references public.financial_accounts(account_id) on delete restrict,
  line_description text,
  debit numeric(18,2) not null default 0 check (debit >= 0),
  credit numeric(18,2) not null default 0 check (credit >= 0),
  created_at timestamptz not null default now(),
  constraint financial_journal_lines_one_side_check
    check ((debit > 0 and credit = 0) or (credit > 0 and debit = 0)),
  constraint financial_journal_lines_number_unique unique (journal_id, line_number)
);

create index if not exists financial_journal_lines_account_idx
  on public.financial_journal_lines(account_id, journal_id);

create table if not exists public.financial_period_closures (
  closure_id uuid primary key default gen_random_uuid(),
  period_start date not null,
  period_end date not null,
  status text not null default 'closed' check (status in ('closed','reopened')),
  notes text,
  closed_by uuid references auth.users(id) on delete set null,
  closed_at timestamptz not null default now(),
  reopened_by uuid references auth.users(id) on delete set null,
  reopened_at timestamptz,
  constraint financial_period_closures_date_check check (period_end >= period_start),
  constraint financial_period_closures_unique unique (period_start, period_end)
);

alter table public.financial_accounts enable row level security;
alter table public.financial_journals enable row level security;
alter table public.financial_journal_lines enable row level security;
alter table public.financial_period_closures enable row level security;

drop policy if exists "financial_accounts_owner_all" on public.financial_accounts;
create policy "financial_accounts_owner_all" on public.financial_accounts
  for all to authenticated
  using (exists (
    select 1 from public.users u
    where u.auth_user_id = auth.uid() and lower(u.role) = 'owner' and u.active = true
  ))
  with check (exists (
    select 1 from public.users u
    where u.auth_user_id = auth.uid() and lower(u.role) = 'owner' and u.active = true
  ));

drop policy if exists "financial_journals_owner_all" on public.financial_journals;
create policy "financial_journals_owner_all" on public.financial_journals
  for all to authenticated
  using (exists (
    select 1 from public.users u
    where u.auth_user_id = auth.uid() and lower(u.role) = 'owner' and u.active = true
  ))
  with check (exists (
    select 1 from public.users u
    where u.auth_user_id = auth.uid() and lower(u.role) = 'owner' and u.active = true
  ));

drop policy if exists "financial_journal_lines_owner_all" on public.financial_journal_lines;
create policy "financial_journal_lines_owner_all" on public.financial_journal_lines
  for all to authenticated
  using (exists (
    select 1 from public.users u
    where u.auth_user_id = auth.uid() and lower(u.role) = 'owner' and u.active = true
  ))
  with check (exists (
    select 1 from public.users u
    where u.auth_user_id = auth.uid() and lower(u.role) = 'owner' and u.active = true
  ));

drop policy if exists "financial_period_closures_owner_all" on public.financial_period_closures;
create policy "financial_period_closures_owner_all" on public.financial_period_closures
  for all to authenticated
  using (exists (
    select 1 from public.users u
    where u.auth_user_id = auth.uid() and lower(u.role) = 'owner' and u.active = true
  ))
  with check (exists (
    select 1 from public.users u
    where u.auth_user_id = auth.uid() and lower(u.role) = 'owner' and u.active = true
  ));

grant select, insert, update, delete on public.financial_accounts to authenticated;
grant select, insert, update, delete on public.financial_journals to authenticated;
grant select, insert, update, delete on public.financial_journal_lines to authenticated;
grant select, insert, update, delete on public.financial_period_closures to authenticated;

insert into public.financial_accounts
  (account_code, account_name, account_type, normal_balance, parent_code, is_system, description)
values
  ('1000','Aset','asset','debit',null,true,'Kelompok akun aset.'),
  ('1100','Kas dan Bank','asset','debit','1000',true,'Kas kecil dan seluruh rekening bank usaha.'),
  ('1110','Kas Usaha','asset','debit','1100',true,'Uang tunai milik usaha.'),
  ('1120','Bank Usaha','asset','debit','1100',true,'Saldo rekening bank milik usaha.'),
  ('1200','Piutang Usaha','asset','debit','1000',true,'Tagihan kepada pelanggan atas barang yang telah diserahkan.'),
  ('1300','Persediaan','asset','debit','1000',true,'Persediaan bahan baku, barang dalam proses, dan barang jadi.'),
  ('1310','Persediaan Bahan Baku','asset','debit','1300',true,'Kain, tinta, bahan sablon, dan bahan produksi lainnya.'),
  ('1320','Persediaan Barang Dalam Proses','asset','debit','1300',true,'Biaya produksi yang masih melekat pada barang belum selesai.'),
  ('1330','Persediaan Barang Jadi','asset','debit','1300',true,'Produk selesai yang belum diserahkan/dijual.'),
  ('1400','Uang Muka dan Biaya Dibayar di Muka','asset','debit','1000',true,'Pembayaran di muka yang manfaatnya belum habis.'),
  ('1500','Aset Tetap','asset','debit','1000',true,'Mesin dan peralatan yang digunakan lebih dari satu periode.'),
  ('1510','Mesin dan Peralatan','asset','debit','1500',true,'Mesin jahit, heat press, komputer, printer, dan peralatan.'),
  ('1590','Akumulasi Penyusutan Aset Tetap','asset','credit','1500',true,'Akumulasi penyusutan aset tetap.'),
  ('2000','Liabilitas','liability','credit',null,true,'Kelompok kewajiban usaha.'),
  ('2100','Utang Usaha','liability','credit','2000',true,'Utang kepada pemasok.'),
  ('2200','Utang Upah','liability','credit','2000',true,'Upah yang sudah menjadi hak pekerja tetapi belum dibayar.'),
  ('2300','Uang Muka Pelanggan','liability','credit','2000',true,'DP pelanggan atas pesanan yang belum diserahkan.'),
  ('2400','Utang Pinjaman','liability','credit','2000',true,'Pinjaman usaha yang belum dilunasi.'),
  ('2500','Utang Pajak','liability','credit','2000',true,'Kewajiban pajak yang belum dibayar.'),
  ('3000','Ekuitas','equity','credit',null,true,'Kelompok modal pemilik dan saldo laba.'),
  ('3100','Modal Pemilik','equity','credit','3000',true,'Setoran modal pemilik ke dalam usaha.'),
  ('3200','Prive Pemilik','equity','debit','3000',true,'Penarikan uang/barang usaha untuk kepentingan pribadi.'),
  ('3300','Saldo Laba','equity','credit','3000',true,'Akumulasi laba/rugi periode sebelumnya.'),
  ('3900','Ikhtisar Laba Tahun Berjalan','equity','credit','3000',true,'Akun penutup laba/rugi periode berjalan.'),
  ('4000','Pendapatan','revenue','credit',null,true,'Kelompok pendapatan usaha.'),
  ('4100','Penjualan Produk','revenue','credit','4000',true,'Pendapatan penjualan produk ONPOINT.'),
  ('4200','Retur dan Potongan Penjualan','revenue','debit','4000',true,'Pengurang pendapatan penjualan.'),
  ('5000','Harga Pokok Penjualan','cogs','debit',null,true,'Biaya persediaan produk yang telah dijual/diserahkan.'),
  ('5100','HPP Bahan Baku','cogs','debit','5000',true,'Biaya bahan baku yang menjadi bagian produk terjual.'),
  ('5200','HPP Tenaga Kerja Produksi','cogs','debit','5000',true,'Biaya jahit dan aplikasi/sablon produksi.'),
  ('5300','HPP Biaya Produksi Lainnya','cogs','debit','5000',true,'Kemasan, finishing, dan biaya produksi lain.'),
  ('6000','Beban Operasional','expense','debit',null,true,'Kelompok beban operasional usaha.'),
  ('6100','Beban Sewa','expense','debit','6000',true,'Sewa tempat usaha.'),
  ('6200','Beban Listrik dan Utilitas','expense','debit','6000',true,'Listrik, air, internet, dan utilitas.'),
  ('6300','Beban Transportasi','expense','debit','6000',true,'Transportasi operasional.'),
  ('6400','Beban Pemasaran','expense','debit','6000',true,'Iklan, promosi, dan pemasaran.'),
  ('6500','Beban Administrasi dan Umum','expense','debit','6000',true,'ATK, administrasi, konsumsi operasional, dan biaya umum.'),
  ('6600','Beban Gaji dan Upah Nonproduksi','expense','debit','6000',true,'Gaji pegawai nonproduksi dan kompensasi nonproduksi.'),
  ('6700','Beban Penyusutan','expense','debit','6000',true,'Beban penyusutan aset tetap.'),
  ('6800','Beban Perbaikan dan Pemeliharaan','expense','debit','6000',true,'Perawatan mesin dan peralatan.'),
  ('6900','Beban Lain-lain','expense','debit','6000',true,'Beban operasional lain yang teridentifikasi.'),
  ('7000','Pendapatan Lain-lain','other_income','credit',null,true,'Pendapatan di luar kegiatan utama.'),
  ('8000','Beban Lain-lain di Luar Operasional','other_expense','debit',null,true,'Beban nonoperasional dan biaya keuangan.'),
  ('8100','Beban Bunga dan Biaya Bank','other_expense','debit','8000',true,'Bunga pinjaman dan biaya administrasi bank.')
on conflict (account_code) do nothing;

commit;
