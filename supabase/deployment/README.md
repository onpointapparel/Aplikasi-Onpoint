# Paket Migrasi Project Order — ONPOINT

**Status: SIAP DITINJAU, BELUM DITERAPKAN.** Semua berkas berada di branch `feature/project-order`. Tidak ada koneksi atau perubahan ke database Supabase produksi dari proses penyusunan ini.

## Isi paket
- `project_order_preflight.sql`: pemeriksaan kompatibilitas Project Order secara read-only.
- `project_order_apply.sql`: paket Project Order dalam satu transaksi PostgreSQL, termasuk RPC `save_project_order_atomic` untuk menyimpan order induk, produk, ukuran, DP awal, dan pelanggan dalam satu transaksi. Fungsi menggunakan SECURITY INVOKER agar grant dan RLS tabel tetap berlaku.
- `community_order_preflight.sql`: pemeriksaan read-only prasyarat Community Order setelah Project Order.
- `community_order_apply.sql`: paket gabungan tiga migrasi Community Order (persistensi, payroll bridge, dan immutability) dalam satu transaksi PostgreSQL.
- `project_order_rollback.sql`: rollback konservatif yang menolak menghapus data Project Order/riwayat payroll. Kolom `orders.order_type` sengaja dipertahankan.
- Belum ada rollback otomatis Community Order karena modul ini mengganti view sumber payroll bersama; gunakan forward-fix yang ditinjau, atau prosedur restore backup yang telah diuji.
- `../drafts/`: sumber SQL per modul yang tetap dipertahankan untuk audit.

## Catatan migrasi Supabase
Berkas resmi untuk migration history Supabase sudah dibuat menggunakan `supabase migration new` dan disimpan di `supabase/migrations/20261204172249_project_order_complete.sql`. Paket `project_order_apply.sql` tetap dipertahankan sebagai salinan SQL terpadu untuk review dan penggunaan terkontrol. CI menjalankan file migration resmi terhadap fixture PostgreSQL yang merepresentasikan skema ONPOINT lama, bukan terhadap database produksi. Jangan mencampur perubahan SQL Editor manual dengan alur migration history karena perubahan remote langsung tidak tercatat oleh migration history.

## Urutan penerapan (operator setelah persetujuan eksplisit)
1. Pastikan branch aplikasi yang akan dipakai sudah sesuai; jangan merge/deploy sebagai bagian dari migrasi ini.
2. Jadwalkan maintenance window. Hentikan sementara input order, payroll, dan pencatatan produksi.
3. Buat **backup penuh yang dapat dipulihkan** sebelum perubahan apa pun. Untuk paket Free, jangan menganggap backup otomatis/PITR tersedia. Siapkan logical database dump yang mencakup schema, data, fungsi, trigger, policy, grant, dan metadata Auth yang diperlukan; ekspor objek Storage secara terpisah. Simpan di luar project dan lakukan uji restore ke lingkungan terisolasi.
   - Ekspor CSV 15 tabel publik yang pernah dibuat adalah backup data parsial saja; itu tidak mencakup schema, constraint, index, RLS, Auth, maupun file Storage, sehingga belum memenuhi syarat backup penuh.
4. Jalankan `project_order_preflight.sql` dengan koneksi database yang benar. Jika ada error, STOP. Jangan mengakali pemeriksaan.
5. Jalankan seluruh isi `project_order_apply.sql` melalui Supabase SQL Editor atau psql sebagai role migrasi yang berwenang. File ini SQL biasa (bukan perintah shell) dan seluruh DDL Project Order berada dalam satu transaksi. Jangan jalankan potongan draft satu per satu.
6. Jalankan `community_order_preflight.sql` secara read-only. Pastikan prasyarat Project Order dan pemetaan Owner/CS/Produksi lengkap.
7. Jalankan seluruh isi `community_order_apply.sql` melalui SQL Editor atau psql. Semua tiga migrasi Community Order berada dalam satu transaksi. Jangan jalankan file sumber satu per satu.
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
17. Ulangi permintaan dengan ID order, produk, ukuran, dan pembayaran yang sama; pastikan upsert tidak menggandakan catatan.

## Rollback
- Rollback bukan tindakan pertama untuk error aplikasi. Jika hanya UI bermasalah, hentikan fitur/rollback aplikasi terlebih dahulu.
- `project_order_rollback.sql` hanya menghapus objek fitur saat belum ada data dan akan **menolak** berjalan jika menemukan tarif, data produk, ukuran, log, komponen, assignment, completion, atau sumber payroll. Jalankan hanya setelah backup diverifikasi dan setelah app versi sebelumnya dipasang.
- Kolom `orders.order_type` tidak dihapus untuk menghindari kehilangan semantik Project Order. Tabel piecework shared hanya dihapus saat ledger kosong.
- Jika sudah ada data Project Order atau payroll, jangan jalankan rollback destruktif. Gunakan forward-fix atau restore backup yang telah diverifikasi dengan prosedur DBA.
- Karena migrasi mengubah fungsi validasi generic piecework, uji fungsi regular di staging terlebih dahulu. Jangan menganggap rollback aplikasi saja mengembalikan definisi fungsi DB.

## Batasan yang diketahui
- Paket telah diuji pada PostgreSQL 17 CI dan Supabase local stack terisolasi. Paket belum dijalankan pada project Supabase remote/produksi; pengujian lokal tidak membuktikan kompatibilitas penuh dengan database produksi yang saat ini dilarang diakses.
- Backup, preflight, penerapan, dan verifikasi di project tujuan harus dilakukan dan disetujui terpisah.


## Membuat migration resmi
- Jalankan workflow **Create Project Order Supabase Migration** secara manual dari tab GitHub Actions dengan memilih branch `feature/project-order`.
- Workflow menggunakan Supabase CLI `migration new project_order_complete` untuk membuat nama file timestamp; lalu menyalin paket `project_order_apply.sql`, memeriksa marker preflight/transaksi, dan meng-commit file ke branch fitur.
- Workflow ini **tidak** menjalankan `supabase link`, `db push`, SQL Editor, atau koneksi database remote. Pembuatan file migration hanya mengatur version control; penerapan database tetap memerlukan backup, preflight pada target, dan persetujuan eksplisit.
