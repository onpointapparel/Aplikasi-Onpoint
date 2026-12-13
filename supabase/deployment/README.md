# Paket Migrasi Project Order — ONPOINT

**Status: SUDAH DITERAPKAN DAN DIUJI DI SUPABASE DEVELOPMENT (13 Desember 2026). BELUM DITERAPKAN KE PRODUKSI.** Semua berkas berada di branch `feature/project-order`. Database produksi dan branch `main` tidak diubah.

## Isi paket
- `project_order_preflight.sql`: pemeriksaan kompatibilitas Project Order secara read-only.
- `project_order_apply.sql`: paket Project Order dalam satu transaksi PostgreSQL, termasuk RPC `save_project_order_atomic`, tenant isolation untuk tabel Project Order, dan pembatasan tenant untuk tabel operasional inti.
- `community_order_preflight.sql`: pemeriksaan read-only prasyarat Community Order setelah Project Order.
- `community_order_apply.sql`: paket Community Order (persistensi, payroll bridge, immutability, tenant isolation, dan least-privilege grants) dalam satu transaksi PostgreSQL.
- `../migrations/20261213110000_project_order_tenant_isolation.sql`: tenant ID, trigger relasi tenant, dan RLS Project Order/piecework.
- `../migrations/20261213113000_community_order_tenant_isolation.sql`: tenant ID, validasi relasi, dan RLS Community Order/payroll.
- `../migrations/20261213120000_core_app_tenant_isolation.sql`: tenant enforcement untuk tabel operasional inti.
- `../migrations/20261213123000_community_order_privilege_hardening.sql`: grant minimum untuk audit revisi dan data upah.
- `../migrations/20261213130000_community_rpc_tenant_hardening.sql`: tenant predicates di dalam RPC `SECURITY DEFINER` Community Order.
- `../migrations/20261213139000_project_safe_employee_view.sql`: employee selector Project Order dengan view `SECURITY INVOKER`.
- `../migrations/20261213140000_safe_tenant_views.sql`: Community work/payroll views `SECURITY INVOKER` di atas fungsi yang memfilter role dan tenant.
- `project_order_rollback.sql`: rollback konservatif yang menolak menghapus data Project Order/riwayat payroll. Kolom `orders.order_type` sengaja dipertahankan.
- Belum ada rollback otomatis Community Order karena modul ini mengganti view sumber payroll bersama; gunakan forward-fix yang ditinjau, atau prosedur restore backup yang telah diuji.
- `../drafts/`: sumber SQL per modul yang tetap dipertahankan untuk audit.

## Status environment
- Project development: `konveksi-management-system-dev` (`dugpkhguktgbmpnlzpfi`), PostgreSQL 17.11.
- Backup snapshot sebelum perubahan dibuat pada schema `onpoint_pre_project_order_backup_20261213`. Ini adalah salinan tabel data, bukan backup penuh fisik/logical.
- Migrasi Project Order, Community Order, dan tenant isolation telah diterapkan ke development. Pengujian transaksi, DP, role, isolasi tenant, produksi, dan payroll dilakukan dengan data uji dalam transaksi yang di-rollback.
- Production belum disentuh. Branch `main` belum disentuh.
- Preview aplikasi untuk pengujian: https://aplikasi-onpoint-git-feature-project-order-onpoint-apparel.vercel.app (terhubung ke Supabase development, bukan produksi).

## Catatan migrasi Supabase
Berkas resmi untuk migration history Supabase sudah dibuat menggunakan `supabase migration new` dan disimpan di `supabase/migrations/20261204172249_project_order_complete.sql`. Paket `project_order_apply.sql` tetap dipertahankan sebagai salinan SQL terpadu untuk review dan penggunaan terkontrol. CI menjalankan file migration resmi terhadap fixture PostgreSQL yang merepresentasikan skema ONPOINT lama, bukan terhadap database produksi. Jangan mencampur perubahan SQL Editor manual dengan alur migration history karena perubahan remote langsung tidak tercatat oleh migration history.

## Urutan penerapan (operator setelah persetujuan eksplisit)
1. Pastikan branch aplikasi yang akan dipakai sudah sesuai; jangan merge/deploy sebagai bagian dari migrasi ini.
2. Jadwalkan maintenance window. Hentikan sementara input order, payroll, dan pencatatan produksi.
3. Buat **backup penuh yang dapat dipulihkan** sebelum perubahan apa pun. Untuk paket Free, jangan menganggap backup otomatis/PITR tersedia. Siapkan logical database dump yang mencakup schema, data, fungsi, trigger, policy, grant, dan metadata Auth yang diperlukan; ekspor objek Storage secara terpisah. Simpan di luar project dan lakukan uji restore ke lingkungan terisolasi.
   - Ekspor CSV 15 tabel publik yang pernah dibuat adalah backup data parsial saja; itu tidak mencakup schema, constraint, index, RLS, Auth, maupun file Storage, sehingga belum memenuhi syarat backup penuh.
4. Jalankan `project_order_preflight.sql` dengan koneksi database yang benar. Jika ada error, STOP. Jangan mengakali pemeriksaan.
5. Jalankan seluruh isi `project_order_apply.sql` melalui Supabase SQL Editor atau psql sebagai role migrasi yang berwenang. Paket ini mencakup Project Order dan tenant isolation, dibungkus satu transaksi. Jangan jalankan potongan draft satu per satu.
6. Jalankan `community_order_preflight.sql` secara read-only. Pastikan prasyarat Project Order dan pemetaan Owner/CS/Produksi lengkap.
7. Jalankan seluruh isi `community_order_apply.sql` melalui SQL Editor atau psql. Paket Community Order, tenant isolation, dan privilege hardening dibungkus satu transaksi. Jangan jalankan file sumber satu per satu.
8. Jalankan checklist validasi Project Order dan Community Order di bawah. Baru setelah lulus, izinkan aplikasi menggunakan fitur ini.

## Dampak dan perlindungan order reguler
- Baris lama `orders` tetap diperlakukan sebagai `REGULAR` melalui default `order_type`; tidak ada update massal ke `orders`, `order_items`, pembayaran, atau payroll historis.
- Tabel Project Order dan payroll sumber khusus dibuat terpisah.
- Generic piecework ledger menolak order bertipe PROJECT agar satu batch tidak masuk ke dua ledger.
- View payroll gabungan membaca sumber reguler dan Project Order tanpa menulis ulang `payroll_items` atau `payroll_payments`.
- Tarif yang dipakai komponen disimpan sebagai snapshot; perubahan master tarif tidak mengubah komponen lama.
- Semua tabel baru di schema public diberi RLS dan grant eksplisit. Tarif hanya dapat dikelola Owner; Produksi dapat melaporkan batch sesuai policy.
- Supabase tidak otomatis mengekspos tabel public baru ke Data API pada project baru/yang mengikuti kebijakan terbaru. Setelah migrasi, pastikan tabel/view yang diperlukan aplikasi memang diekspos melalui Data API settings; GRANT dan RLS tetap wajib, dan akses anon tidak diberikan.
- Migrasi menyentuh fungsi validasi generic piecework untuk memisahkan REGULAR vs PROJECT. Karena itu, wajib uji regresi order reguler sebelum membuka fitur.

## Validasi pasca-migrasi
1. Tabel `community_projects`, `community_deposits`, `community_production_batches`, serta tabel invoice/produksi terkait tersedia.
2. `v_community_batch_work_detail` dapat dibaca Owner/CS/Produksi tanpa membuka tarif atau nominal upah.
3. `v_community_piecework_payroll_detail` hanya menampilkan rincian nominal kepada Owner.
4. Sinkronisasi Sablon Community Order idempotent dan mempertahankan upah manual serta pembayaran yang sudah tercatat.
5. `public.sewing_rate_catalog` ada dan Owner dapat insert/update tarif.
6. CS dan Produksi dapat membaca tarif tetapi tidak dapat mengubahnya.
7. Order lama tanpa `order_type` tetap terbaca sebagai REGULAR.
8. Buat Project Order dummy hanya di lingkungan uji; pastikan produk dan ukuran tersimpan melalui RPC atomik `save_project_order_atomic` bersama transaksi DP dan pelanggan.
9. Pastikan satu order REGULAR dapat dicatat melalui `production_piecework_completions` dan tampil tepat sekali pada `v_onpoint_piecework_payroll_sources`.
10. Pastikan insert Project Order ke generic ledger ditolak.
11. Pastikan penyelesaian jahit Project Order menghasilkan tepat satu `project_order_payroll_sources` row.
12. Pastikan alokasi dan completion melebihi target ditolak.
13. Pastikan pembayaran payroll historis dan `payroll_payments` tidak berubah.
14. Pastikan hasil payroll Jahit dan Sablon Community Order cocok dengan rincian completion dan tarif snapshot.
15. Cek Data API exposure/grants dan RLS per role. Jangan membuka akses anon.
16. Uji CS dapat membuat Project Order, Produksi ditolak membuatnya, dan kegagalan pada produk/ukuran/DP/pelanggan membatalkan seluruh transaksi tanpa menyisakan data parsial.
17. Uji isolasi lintas tenant: akun tenant A tidak boleh membaca/mengubah order, produk, pembayaran, pelanggan, Community Order, atau payroll tenant B.
18. Pastikan seluruh tabel baru memiliki `tenant_id NOT NULL`, FK ke `public.tenants`, trigger enforcement, dan policy RLS tenant-scoped.
19. Pastikan tabel audit revisi hanya memiliki grant SELECT/INSERT dan tabel rincian upah tidak dapat diubah langsung oleh CS/Produksi.
20. Uji RPC `SECURITY DEFINER` dengan ID lintas tenant untuk assignment, completion, invoice, pembayaran, dan sinkronisasi payroll; semuanya harus ditolak.
21. Pastikan view operasional menggunakan `security_invoker=true`, dan fungsi data sensitif memfilter role serta tenant.
22. Ulangi permintaan dengan ID order, produk, ukuran, dan pembayaran yang sama; pastikan upsert tidak menggandakan catatan.

## Rollback
- Rollback bukan tindakan pertama untuk error aplikasi. Jika hanya UI bermasalah, hentikan fitur/rollback aplikasi terlebih dahulu.
- `project_order_rollback.sql` hanya menghapus objek fitur saat belum ada data dan akan **menolak** berjalan jika menemukan tarif, data produk, ukuran, log, komponen, assignment, completion, atau sumber payroll. Jalankan hanya setelah backup diverifikasi dan setelah app versi sebelumnya dipasang.
- Kolom `orders.order_type` tidak dihapus untuk menghindari kehilangan semantik Project Order. Tabel piecework shared hanya dihapus saat ledger kosong.
- Jika sudah ada data Project Order atau payroll, jangan jalankan rollback destruktif. Gunakan forward-fix atau restore backup yang telah diverifikasi dengan prosedur DBA.
- Karena migrasi mengubah fungsi validasi generic piecework, uji fungsi regular di staging terlebih dahulu. Jangan menganggap rollback aplikasi saja mengembalikan definisi fungsi DB.

## Batasan yang diketahui
- Paket telah diuji pada Supabase development remote, PostgreSQL 17 CI, dan Supabase local stack terisolasi. Pengujian remote hanya pada project development yang terpisah; belum ada penerapan atau verifikasi pada database produksi.
- Backup, preflight, penerapan, dan verifikasi di project tujuan harus dilakukan dan disetujui terpisah.


## Membuat migration resmi
- Jalankan workflow **Create Project Order Supabase Migration** secara manual dari tab GitHub Actions dengan memilih branch `feature/project-order`.
- Workflow menggunakan Supabase CLI `migration new project_order_complete` untuk membuat nama file timestamp; lalu menyalin paket `project_order_apply.sql`, memeriksa marker preflight/transaksi, dan meng-commit file ke branch fitur.
- Workflow ini **tidak** menjalankan `supabase link`, `db push`, SQL Editor, atau koneksi database remote. Pembuatan file migration hanya mengatur version control; penerapan database tetap memerlukan backup, preflight pada target, dan persetujuan eksplisit.
