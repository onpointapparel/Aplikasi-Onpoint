# Project Order — Laporan Validasi Fitur Jahit & Payroll

Tanggal validasi: 4 Desember 2026  
Branch: `feature/project-order`  
Commit validasi terakhir: `d6a1908dd0fea9577037160155824f04dd187f9d`

## Perubahan pada tahap ini

- Memperbaiki objek Project Order lokal agar langsung menyertakan `projectProducts` setelah order dibuat. Workspace Jahit dapat membaca produk baru tanpa menunggu reload dari cloud.
- Menambahkan regression guard statis untuk memastikan kontrak order → produk → ukuran → workspace jahit → sumber payroll tetap tersedia.
- Memperluas Auth/PostgREST smoke test untuk dua batch penyelesaian parsial, penolakan replay completion ID, pembatasan akses payroll untuk CS, serta larangan Produksi mengubah sumber payroll.
- Memperbaiki cara pengujian larangan akses Produksi ke payroll agar benar-benar menguji UPDATE terhadap baris yang ada, bukan INSERT yang gagal karena unique/FK constraint.

## Hasil CI pada commit validasi

| Workflow | Hasil |
|---|---|
| Project Order CI (JavaScript + PostgreSQL) | PASS |
| Local Supabase CI (Auth + PostgREST + PostgreSQL + RLS) | PASS |

Local Supabase CI menjalankan stack lokal terisolasi, menerapkan draft SQL pada database sementara, membuat akun Auth Owner/CS/Produksi, dan menguji akses menggunakan JWT per peran.

## Cakupan yang telah diuji

- Sintaks seluruh blok JavaScript inline.
- Enam kontrak integrasi frontend Project Order.
- Penerapan ulang draft SQL tanpa menggandakan sumber payroll.
- RLS dan akses direktori penjahit terbatas.
- Penolakan CS mengubah master tarif dan membaca nominal payroll.
- Produksi dapat mengirim completion batch parsial.
- Satu completion menghasilkan satu sumber payroll menggunakan rate snapshot.
- Pengiriman ulang completion ID ditolak.
- Produksi tidak dapat mengubah baris sumber payroll.
- Total dua batch tercermin pada rekap sumber payroll Owner.
- Pencegahan alokasi dan completion melebihi target.
- Integrasi sumber payroll reguler dan Project Order tanpa menggunakan generic ledger untuk Project Order.

## Batas validasi

- Belum dilakukan browser E2E menggunakan akun dan sesi aplikasi yang sesungguhnya.
- Belum dilakukan uji konkurensi multi-user melalui browser.
- Belum dilakukan migrasi ke Supabase proyek mana pun.
- Draft SQL masih perlu final review dan rencana rollback sebelum penerapan yang disetujui.

## Perlindungan lingkungan

- Tidak ada SQL yang dijalankan pada Supabase produksi.
- Tidak ada perubahan pada branch `main`.
- Tidak ada merge atau deployment.
- Semua perubahan hanya berada pada branch `feature/project-order`.

## Perbaikan integrasi workspace jahit (4 Desember 2026)

- Memperbaiki proses pemuatan workspace: sinkronisasi daftar komponen ke worklist kini mengambil elemen DOM secara eksplisit, tidak lagi mereferensikan variabel `body` yang tidak dideklarasikan.
- Kegagalan query direktori penjahit aktif yang bukan karena tabel/view belum tersedia kini ditampilkan sebagai error, bukan diam-diam dianggap daftar karyawan kosong.
- Menghapus pembacaan `rate_per_piece` dari view direktori penjahit karena view memang hanya mengekspos identitas, nama, divisi, dan status aktif.
- Menambahkan regression guards untuk kedua perilaku tersebut.

## Hasil CI setelah perbaikan

| Workflow | Run | Hasil |
|---|---:|---|
| Project Order CI | 54 | PASS |
| Project Order Local Supabase CI | 17 | PASS |

Local Supabase CI berhasil menjalankan stack Supabase lokal, health check Auth/PostgREST, pemeriksaan sintaks JavaScript, penerapan draft SQL pada database sementara, tes integrasi PostgreSQL, serta tes JWT dan RLS untuk Owner/CS/Produksi.

Catatan tetap berlaku: ini bukan browser E2E dengan sesi aplikasi pengguna. Tidak ada migrasi ke Supabase produksi, merge, atau deployment.


## Paket migrasi Project Order, validasi, dan rollback (4 Desember 2026)

### Berkas deployment
- `supabase/deployment/project_order_preflight.sql`: pemeriksaan read-only untuk relasi, tipe kolom kunci, role mapping, dan nilai `orders.order_type`.
- `supabase/deployment/project_order_apply.sql`: paket gabungan empat draft SQL (Project Order, payroll bridge, piecework regular, unified payroll) dalam satu transaksi. Jika satu pernyataan gagal, seluruh transaksi dibatalkan.
- `supabase/deployment/project_order_rollback.sql`: rollback konservatif. Menolak berjalan bila ada tarif, produk, ukuran, log, komponen, assignment, completion, atau sumber payroll; mempertahankan `orders.order_type` untuk menjaga semantik order.
- `supabase/deployment/README.md`: prosedur backup, preflight, penerapan, validasi, dan batasan rollback.
- `tests/project-order/sql/rollback_smoke.sql`: uji rollback pada database kosong terisolasi.

### Perlindungan order reguler
- CI menggunakan fixture dengan bentuk tabel `orders` lama (tanpa `order_type`) dan satu order lama sebelum migrasi.
- Setelah migrasi, test memastikan order lama tetap bertipe `REGULAR`.
- Test payroll memastikan order REGULAR tetap diterima pada ledger generic, sedangkan PROJECT ditolak dari ledger tersebut.
- View gabungan membaca sumber REGULAR dan PROJECT; migrasi tidak menulis ulang `payroll_items` atau `payroll_payments`.
- Tidak ada update massal atas `orders`, `order_items`, pembayaran, atau riwayat payroll.

### Hasil validasi
- Project Order CI run 83: **success** (pemeriksaan JS, migrasi paket pada PostgreSQL 16, integration tests, dan rollback smoke test database kosong).
- Project Order Local Supabase CI run 46: **success** (stack Supabase lokal, Auth/PostgREST smoke tests, penerapan paket SQL, dan uji akses role-based).
- Pengujian ini hanya pada database CI/terisolasi. Tidak ada koneksi, query, perubahan, atau deployment ke Supabase produksi.
- Paket masih berupa SQL deployment/review; sebelum deployment yang dikelola Supabase CLI, SQL final harus dimasukkan ke migration file bernomor yang dibuat dengan `supabase migration new`, diuji lokal, dan dicatat dalam migration history.

### Status gerbang produksi
**Belum siap diterapkan ke produksi tanpa langkah operasional tambahan.** Perlu backup database yang dapat dipulihkan, review akhir struktur aktual pada lingkungan yang diizinkan, formalization migration history, uji browser end-to-end, dan persetujuan eksplisit sebelum menyentuh database produksi.
