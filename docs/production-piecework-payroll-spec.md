# Production piecework tariff and payroll integration — implementation specification

## Confirmed decisions
- Pay basis: per physical piece completed.
- Worker allocation: individually attributed completion records per employee.
- Bonus/free pieces: included in paid production quantity.
- Owner can edit tariffs in a dedicated Production Tariff settings form; no tariff inputs in the order form.
- Tariff changes apply prospectively. Each completion stores an immutable rate snapshot.
- Sablon DTF: Jahit component only.
- Jersey: Jahit component only.
- Sablon Plastisol: separate Jahit and Sablon components.
- Bordir: Jahit component only.
- No payroll recap or payroll menu inside Community Order.
- Work completion should feed the existing Gaji Karyawan module.

## UI specification
1. Add Owner-only "Pengaturan Tarif Produksi" section in Gaji Karyawan.
2. Two editable tariff groups: Jahit and Sablon.
3. Rows: Kaos DTF/Jahit, Jersey/Jahit, Plastisol/Jahit, Plastisol/Sablon, Bordir/Jahit.
4. Owner saves rates independently. Order form continues to show only application type; it does not expose payroll rate fields.
5. Production completion form captures order/product, application type, division, employee, completed quantity (including bonus pieces), completion date, and note.
6. Employee and division must match. Plastisol requires two independent work records; other applications only Jahit.
7. Payroll view aggregates completion records by employee and payroll period; details remain auditable.

## Data integrity and payroll safety
- Existing payroll_items has one row per employee/period. Do not insert a second summary row for each division.
- Current syncJahitPayroll() selects one Jahit employee for regular orders and overwrites the employee-period snapshot. Do not alter this behavior until a safe merged-source refactor is ready.
- New completion ledger and rollup view are drafted separately. A subsequent approved migration/refactor must merge existing regular payroll + manual sablon payroll + new individually attributed completion records without double counting or overwriting paid amounts.
- Closed payroll periods reject new completion entries; late work must be assigned to a valid open period or handled through an explicit adjustment workflow.
- Rate snapshot and amount must be computed/validated server-side before production use.
- Bonus qty is included in qty_completed and payroll amount.
- No SQL from this draft has been run. RLS, triggers, server-side rate resolution, role mapping, and safe payroll merge remain required before production activation.

## Scope boundary
- No production database changes, no changes to main, no writes to payroll_items by this draft.


## 14. Pengamanan draft SQL — 2 Desember 2026

Draft `supabase/drafts/20261202_piecework_rates_payroll_draft.sql` diperkuat pada branch pengembangan:

- RLS aktif untuk dua tabel baru.
- Pembacaan tarif dibatasi ke anggota tim yang role-nya tervalidasi melalui `public.users.auth_user_id = auth.uid()`.
- Hanya Owner yang dapat mengubah katalog tarif.
- Catatan completion hanya dapat dibuat oleh Owner/Produksi; tidak tersedia policy UPDATE/DELETE untuk menjaga jejak catatan.
- Trigger database mengambil tarif dari katalog aktif, memeriksa divisi karyawan, aplikasi, periode OPEN, dan tanggal completion.
- Nilai tarif yang dikirim browser tidak dipercaya; trigger menggantinya dengan tarif dari katalog.
- View rollup tetap read-only dan tidak menulis ke `payroll_items`.

### Batasan yang masih terbuka

- Fungsi role mengasumsikan kolom `public.users.active` tersedia, sesuai pola pada draft Project Order. Kolom dan mapping ini harus diverifikasi lagi di staging sebelum migrasi.
- Koreksi/reversal completion belum tersedia. Karena itu catatan completion belum boleh digunakan untuk transaksi produksi sebelum prosedur koreksi disepakati.
- Integrasi dengan `payroll_items` belum dilakukan. Fungsi `syncJahitPayroll()` saat ini menghitung order reguler berdasarkan status dan memilih satu karyawan Jahit, sementara completion baru berpotensi mencatat pekerjaan dari order yang sama. Menjumlahkan keduanya tanpa sumber alokasi yang tegas akan menghitung upah ganda.
- Form completion generik dan assignment/batch Project Order masih merupakan dua jalur pencatatan. Keduanya harus disatukan atau diberi batas order yang eksklusif sebelum integrasi payroll.

**Status:** draft SQL diperkuat saja. Tidak ada SQL dijalankan, tidak ada tabel produksi dibuat, dan tidak ada data payroll diubah.


## 15. Penyatuan sumber borongan dengan Project Order — 2 Desember 2026

Keputusan teknis:
- Order REGULAR dicatat pada `production_piecework_completions`.
- Order PROJECT dicatat melalui `project_order_sewing_completions` dan sumber payroll `project_order_payroll_sources`.
- Order PROJECT ditolak oleh trigger pada ledger generik, sehingga satu batch tidak dapat dicatat pada dua jalur.
- View `v_onpoint_piecework_payroll_sources` menyatukan kedua jalur secara read-only dengan `source_type` dan `source_key` untuk audit.
- View `v_onpoint_piecework_payroll_summary` menyediakan rekap per periode, karyawan, divisi, dan jenis sumber.

Perubahan frontend branch:
- `syncJahitPayroll()` membaca view sumber gabungan, bukan hanya tabel sumber Project Order.
- Order REGULAR yang memiliki minimal satu completion Jahit pada periode tersebut dikeluarkan seluruhnya dari fallback lama berbasis status order. Qty yang dibayar kemudian hanya berasal dari completion batch aktual; ini menghindari penghitungan ganda untuk batch parsial.
- Order REGULAR tanpa completion ledger tetap menggunakan mekanisme lama sebagai jalur kompatibilitas.
- Form borongan generik hanya menampilkan order REGULAR; Project Order tetap memakai alur completion komponen jahit.
- Ringkasan payroll tetap satu `payroll_items` per karyawan/periode dan pembayaran tetap dibaca dari `payroll_payments`.

File draft baru:
- `supabase/drafts/20261202_unified_piecework_payroll_draft.sql`

Urutan migrasi staging:
1. `20261130_project_order_schema_draft.sql`
2. `20261130_project_order_payroll_bridge_draft.sql`
3. `20261202_piecework_rates_payroll_draft.sql`
4. `20261202_unified_piecework_payroll_draft.sql`

Batasan:
- Seluruh SQL masih draft; belum dijalankan pada Supabase.
- Tidak ada perubahan pada `main` atau database produksi.
- Sinkronisasi Jahit pada frontend branch sekarang mensyaratkan view dan tabel sumber gabungan tersedia. Jangan deploy perubahan ini ke lingkungan yang belum menjalankan migrasi staging.
- Order REGULAR yang sudah mulai menggunakan completion ledger akan dibayar berdasarkan qty batch yang tercatat, bukan otomatis seluruh qty order. Sisa pekerjaan harus dilaporkan sebagai completion berikutnya.
- Sinkronisasi Sablon manual belum diubah dalam tahap ini; integrasi divisi Sablon memerlukan alur rekonsiliasi tersendiri sebelum diaktifkan.
- Koreksi/reversal completion, penutupan periode secara atomik, dan pengamanan RLS existing payroll masih harus diuji sebelum produksi.

Status: implementasi desain sumber gabungan dan refactor frontend awal selesai di branch pengembangan; belum diuji end-to-end karena database staging belum disiapkan.


## 16. Alur operasional komponen jahit Project Order — 3 Desember 2026

Alur aplikasi pada branch `feature/project-order`:
1. Owner membuat master tarif pada `sewing_rate_catalog`. Tarif baru hanya berlaku untuk komponen baru; tarif komponen tersimpan sebagai `rate_snapshot`.
2. Owner/CS memilih produk Project Order, memilih tarif/komponen, lalu memasukkan qty berbayar dan bonus. Total target komponen tidak boleh melebihi qty produk.
3. Owner/CS membagi target komponen ke satu atau beberapa penjahit. Trigger database mengunci baris komponen dan menolak total alokasi aktif yang melebihi target.
4. Owner/Produksi mencatat hasil jahit dalam batch parsial. Trigger menolak akumulasi completion yang melebihi qty assignment.
5. Trigger `create_project_order_payroll_source_after_completion` mencari periode payroll OPEN yang mencakup tanggal completion, lalu membuat sumber payroll idempoten berdasarkan `completion_id`. Tarif dan jumlah berasal dari snapshot komponen serta completion, bukan nilai tarif dari browser.

Akses aplikasi: Owner mengelola tarif; Owner/CS mengatur komponen dan assignment; Owner/Produksi melaporkan completion. RLS dan trigger tetap menjadi otoritas akhir.

Pengujian: GitHub Actions menjalankan JavaScript syntax check dan SQL integration test pada PostgreSQL 16 sementara. Pengujian ini tidak mengakses Supabase maupun database produksi. Supabase Auth/RLS/PostgREST dan perilaku browser nyata masih memerlukan verifikasi terpisah sebelum deployment.

Status: implementasi UI dan draft SQL ada di branch pengembangan; tidak ada migrasi yang diterapkan ke Supabase produksi.
