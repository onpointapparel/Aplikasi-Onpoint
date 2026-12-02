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
