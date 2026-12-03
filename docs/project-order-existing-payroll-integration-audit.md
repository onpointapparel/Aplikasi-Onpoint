# Audit Integrasi Project Order dengan Payroll ONPOINT yang Berjalan

Tanggal audit: 30 November 2026
Branch pengembangan: `feature/project-order`
Status: audit read-only dan rancangan integrasi. Tidak ada SQL write atau perubahan aplikasi produksi.

## 1. Hasil pemeriksaan struktur Supabase

Database aktif yang diperiksa: project `feuycibgkdiyzvrvltbc`.

Tabel payroll yang benar-benar ada:

### `employees`
- `employee_id` text, primary key
- `name` text
- `division` text, default `Jahit`
- `rate_per_piece` numeric, default 4000
- `active` boolean
- timestamps

### `payroll_periods`
- `period_id` text, primary key
- `period_name` text
- `start_date`, `end_date` date
- `status` text, default `OPEN`
- `closed_at` timestamptz

### `payroll_items`
- `payroll_item_id` text, primary key
- `period_id` text, FK ke `payroll_periods.period_id`
- `employee_id` text, FK ke `employees.employee_id`
- `employee_name`, `division`
- `qty`, `rate`, `gross_amount`, `paid_amount`, `remaining_amount`
- `status`, `notes`, timestamps
- UNIQUE (`period_id`, `employee_id`): hanya satu ringkasan payroll per karyawan dalam satu periode.

### `payroll_payments`
- `payment_id` text, primary key
- `payroll_item_id` text, FK ke `payroll_items.payroll_item_id`
- `payment_date`, `payer_name`, `amount`, `method`, `note`, `created_by`, timestamps

Tidak ditemukan kolom sumber Project Order pada `payroll_items`. Struktur pembayaran payroll mengacu ke satu ringkasan karyawan-periode.

## 2. Temuan implementasi frontend yang ada

File `index.html` pada branch ini memuat fungsi:
- `loadPayrollData()`: memuat employees, payroll_periods, payroll_items, payroll_payments.
- `getPayrollEmployeeItem(periodId, employeeId)`: mengambil satu item payroll per karyawan-periode.
- `syncJahitPayroll()`: memilih satu karyawan Jahit, menghitung order reguler dengan status `QC & Packing` atau `Selesai / Lunas`, kemudian melakukan upsert ke `payroll_items` dengan konflik `period_id,employee_id`.
- `closePayrollPeriod()`: mengubah status periode menjadi `CLOSED`.

Implikasi: jika Project Order menulis payroll item sendiri, ia akan bertabrakan dengan UNIQUE period-karyawan. Jika sinkronisasi reguler dijalankan setelahnya, fungsi reguler saat ini dapat menimpa qty dan gross Project Order karena fungsi itu menghitung ulang total order reguler dan meng-upsert nilai total sebagai satu snapshot.

Karena itu, Project Order tidak boleh meng-upsert payroll_items secara langsung tanpa mengubah strategi agregasi reguler.

## 3. Rancangan integrasi yang aman

Gunakan dua lapisan:

1. **Detail sumber borongan Project Order**: satu record per batch selesai jahit dan per penjahit, dengan komponen, kuantitas, tarif snapshot, nominal, waktu selesai, dan periode payroll.
2. **Ringkasan payroll ONPOINT**: tetap satu `payroll_items` per karyawan-periode, menggabungkan:
   - kontribusi order reguler dari mekanisme yang ada;
   - kontribusi Project Order dari ledger detail.

Alur:
`Project Order → Product → Sewing Component → Assignment → Completion Batch → Project Payroll Source → Payroll Aggregate → payroll_items → payroll_payments`

### Formula per batch
- `payroll_qty = completed_qty` termasuk bonus.
- `payroll_amount = completed_qty × rate_snapshot`.
- Tarif diambil dari snapshot komponen, bukan `employees.rate_per_piece`, karena satu penjahit dapat menerima tarif berbeda untuk atasan dan celana.

### Formula ringkasan per karyawan-periode
- `total_qty = regular_qty + project_component_qty`
- `total_gross = regular_gross + project_component_amount`
- Karena dapat ada beberapa tarif, `payroll_items.rate` tidak lagi dapat dianggap tarif tunggal yang otoritatif untuk Project Order. Jika UI masih memerlukan angka rate, tampilkan tarif rata-rata tertimbang `total_gross / total_qty` sebagai informasi saja, sementara detail tarif per komponen tetap ditampilkan dari ledger.
- `paid_amount` harus tetap berasal dari `payroll_payments`; jangan mengubah atau membuat pembayaran baru ketika sinkronisasi borongan dilakukan.
- `remaining_amount = total_gross - paid_amount`.

## 4. Idempotensi dan periode

- Setiap completion batch harus memiliki ID unik.
- Satu completion batch hanya boleh menghasilkan satu payroll source. Terapkan UNIQUE pada `completion_id`.
- Sinkronisasi ulang membaca ulang source yang sudah ada; jangan menambah qty/upah secara increment tanpa deduplikasi.
- Completion hanya boleh dialokasikan ke periode `OPEN` yang tanggalnya mencakup `completed_at`.
- Periode `CLOSED` menolak source baru dan perubahan sumber payroll.
- Jika batch selesai pada tanggal di luar periode terbuka, sistem menolak sinkronisasi dan meminta Owner memilih periode terbuka yang sesuai atau melakukan prosedur koreksi ter-audit.
- Koreksi sumber payroll harus memakai reversal/correction yang tercatat, bukan menghapus riwayat batch.

## 5. Alokasi beberapa penjahit

- Satu komponen dapat memiliki beberapa assignment.
- Total assignment aktif untuk komponen tidak boleh melebihi target (paid + bonus).
- Completion tiap assignment tidak boleh melebihi qty yang dialokasikan.
- Total completion semua assignment tidak boleh melebihi target komponen.
- Jika satu komponen dibagi ke beberapa penjahit, masing-masing batch menjadi sumber payroll bagi penjahit yang mengerjakannya.
- Reassignment hanya berlaku pada sisa qty yang belum selesai; riwayat completion tidak boleh dipindahkan atau dihapus.

## 6. Perubahan aplikasi yang diperlukan sebelum integrasi aktif

1. Ubah `syncJahitPayroll()` agar tidak lagi menimpa kontribusi Project Order. Perhitungan reguler dan Project harus dijumlahkan secara deterministik dari sumber masing-masing.
2. Tambahkan tampilan rincian borongan per Project Order/komponen pada detail karyawan-periode.
3. Tambahkan aksi Owner untuk memproses batch selesai jahit menjadi sumber payroll.
4. Tambahkan laporan penyelesaian jahit untuk Produksi; Produksi tidak boleh mengubah tarif.
5. Pastikan payroll payment tetap memakai `payroll_item_id` ringkasan yang sama.
6. Uji kasus order reguler dan Project Order bercampur dalam satu periode serta pembayaran sebagian.

## 7. Keamanan yang ditemukan

Pada saat audit, policy RLS untuk `employees`, `payroll_items`, dan `payroll_periods` masing-masing mengizinkan `ALL` kepada role `authenticated` dengan kondisi `true`. Policy `payroll_payments` juga mengizinkan `ALL` kepada `authenticated`. Ini bukan pembatasan Owner-only.

Karena keputusan bisnis menyatakan hanya Owner boleh mengubah master tarif dan data payroll sensitif, integrasi aktif tidak boleh mengandalkan kontrol UI saja. Sebelum tabel Project Order diekspos melalui Data API:
- RLS harus diaktifkan dan policy role harus didesain berdasarkan mapping `public.users.auth_user_id` dan `public.users.role` yang tervalidasi.
- Hanya Owner yang boleh INSERT/UPDATE/disable master tarif dan koreksi payroll.
- Produksi hanya boleh mencatat completion sesuai hak akses yang disetujui.
- CS boleh membuat order dan memilih tarif aktif, tetapi tidak boleh mengubah nominal tarif.
- Hindari mengasumsikan klaim `user_metadata` aman untuk otorisasi. Gunakan role claim yang dikelola server atau lookup profil yang tervalidasi.

Policy saat ini yang broad harus ditangani sebagai pekerjaan keamanan terpisah; jangan memperluasnya ke tabel baru.

## 8. Rencana implementasi bertahap

### Tahap A — Selesai pada audit ini
- Verifikasi struktur tabel payroll dan constraint.
- Identifikasi konflik UNIQUE period-karyawan dan potensi overwrite dari sync reguler.
- Tetapkan rancangan ledger sumber Project Order dan rollup ke payroll lama.

### Tahap B — Draft teknis di branch
- Siapkan SQL draft untuk ledger Project Order yang terhubung ke payroll period, employee, dan payroll item.
- Siapkan rancangan fungsi agregasi transaksional dan pemeriksaan periode terbuka.
- Belum menjalankan SQL pada Supabase.

### Tahap C — Implementasi frontend pada branch
- UI Owner untuk master tarif, assignment, completion batch, dan detail payroll.
- UI Produksi untuk input qty selesai jahit.
- Integrasikan regular + project rollup tanpa mengubah perilaku order reguler yang tidak terkait.

### Tahap D — Uji dan persetujuan
- Uji di database staging/salinan, bukan production.
- Uji duplikasi sync, batch parsial, bonus, multi-tarif, multi-penjahit, periode tutup, pembayaran sebagian, dan order reguler bersamaan.
- Minta persetujuan eksplisit sebelum migrasi ke database produksi.

## 9. Batasan audit

Audit ini hanya membaca metadata skema, constraint, policy RLS, dan kode frontend di branch. Tidak ada SELECT isi nama karyawan atau nominal gaji individual, tidak ada DDL/DML, tidak ada perubahan pada Supabase, dan tidak ada perubahan branch `main`.


## 10. Implementasi awal agregasi di frontend branch (30 November 2026)

File `index.html` pada branch `feature/project-order` telah diperbarui pada fungsi `syncJahitPayroll()`:

- Order reguler secara eksplisit mengecualikan `orderType/order_type = PROJECT`.
- Sumber Project Order dibaca dari `project_order_payroll_sources`, difilter berdasarkan periode, karyawan terpilih, dan divisi Jahit.
- Qty dan nominal Project Order dijumlahkan dari ledger; proses ini bersifat read-and-recompute, bukan increment, sehingga klik sinkron berulang tidak menambah nilai sumber.
- Total payroll dihitung sebagai `regularQty + projectQty` dan `regularGross + projectGross`.
- Tarif ringkasan disimpan sebagai tarif rata-rata tertimbang; rincian tarif per komponen tetap berada di ledger.
- Nilai pembayaran yang sudah tercatat tetap dibaca dari `payroll_payments`; sinkronisasi tidak membuat pembayaran.

### Batasan implementasi awal

- Pemilihan karyawan masih mengikuti perilaku UI lama: sinkronisasi satu karyawan Jahit per tindakan. Operator perlu mengulangi untuk karyawan lain.
- Untuk order reguler, fungsi lama masih menganggap semua order reguler eligible sebagai milik karyawan yang dipilih. Ini mempertahankan perilaku lama dan perlu ditinjau sebelum produksi jika order reguler perlu dialokasikan ke banyak penjahit.
- Jika tabel ledger Project Order belum ada, error relasi tidak ditemukan ditangani sebagai belum ada sumber Project Order agar sinkronisasi reguler tetap berjalan. Error lain membatalkan sinkronisasi.
- Ini belum aman untuk produksi sampai SQL bridge, RLS, dan refactor sumber order reguler diuji di staging. Perlu juga memverifikasi bahwa data `appData.orders` memuat `order_type` dengan mapping yang benar.
- Fungsi frontend ini bukan pengganti transaksi database atomik. Penguncian periode, otorisasi Owner, validasi sumber, dan agregasi final harus ditegakkan di database/server.



## 11. Pemetaan tipe order ditambahkan di branch

Pada `index.html`:
- Mapper data order dari Supabase kini membaca `order_type` menjadi `orderType` (fallback `REGULAR`).
- `orderToRow()` menyimpan `order_type`.
- Form order reguler menetapkan `orderType: REGULAR` dan mempertahankan tipe lama saat edit.

Penting: kode ini bergantung pada kolom `orders.order_type` dari base schema draft. Terapkan dan uji di staging sebelum menjalankan build ini. Jangan deploy kode ini ke produksi sebelum migrasi staging tervalidasi.


## 12. UI rincian payroll karyawan ditambahkan di branch

File `index.html`:
- Tombol **Rincian** ditambahkan pada setiap baris payroll karyawan.
- Modal rincian menampilkan qty total, total upah, sudah dibayar, dan sisa.
- Bagian order reguler membaca informasi subtotal dari catatan sinkronisasi payroll.
- Bagian Project Order membaca detail `project_order_payroll_sources` per completion batch: ID batch, qty selesai, tarif snapshot, dan nominal upah.
- Tampilan menangani kondisi ledger belum tersedia dengan pesan yang informatif.
- Query detail dibatasi pada periode payroll, employee ID, dan divisi Jahit.

### Batasan UI saat ini
- Ledger draft yang ada belum menyimpan atau mengekspos nama komponen dan nama Project Order pada query detail ini. Maka tampilan sementara mengidentifikasi sumber dengan ID completion batch. Untuk label "Atasan Jersey"/"Celana Jersey" dan nama proyek, perlu menambahkan query join/view detail setelah nama kolom dan foreign key pada base draft final diverifikasi.
- Rincian order reguler masih berdasarkan ringkasan teks pada `payroll_items.notes`, bukan ledger order-reguler per pekerja.
- UI hanya menampilkan data yang sudah tersedia pada tabel payroll; belum ada batch completion Project Order yang aktif di database.
- Tidak ada SQL dijalankan dan tidak ada data payroll produksi yang diubah.


## 13. Rincian payroll ditingkatkan dengan label produk dan komponen

Pada branch `feature/project-order`:
- Draft SQL bridge menambahkan view read-only `v_project_order_payroll_detail`.
- View mengikuti relasi yang didefinisikan pada base draft: payroll source → completion → assignment → sewing component → product → parent order.
- Modal Rincian pada `index.html` kini membaca view tersebut dan menampilkan ID order, nama produk, nama/jenis komponen, tanggal selesai, qty, tarif snapshot, dan nominal.
- Tidak menampilkan nama pelanggan karena kolom nama pelanggan pada tabel `orders` belum diverifikasi dalam draft skema yang menjadi dasar perubahan ini.
- Perubahan ini hanya pada branch pengembangan. SQL tetap berupa draft dan belum dijalankan pada Supabase.


## 15. Penyatuan ledger borongan reguler dan Project Order (2 Desember 2026)

Implementasi branch dilanjutkan dengan batas sumber yang eksplisit:
- `production_piecework_completions` hanya untuk order `REGULAR`.
- `project_order_sewing_completions` → `project_order_payroll_sources` hanya untuk order `PROJECT`.
- Trigger pada ledger generik menolak order bertipe `PROJECT`.
- View `v_onpoint_piecework_payroll_sources` menjadi sumber baca gabungan dengan identitas asal; view summary mengelompokkan qty dan nominal per periode/karyawan/divisi/sumber.

Refactor `syncJahitPayroll()`:
- Membaca qty dan nominal dari view sumber gabungan.
- Mengambil daftar order REGULAR yang sudah memiliki completion Jahit pada periode aktif.
- Mengeluarkan order tersebut dari fallback legacy berbasis status, sehingga qty fisik yang sama tidak dihitung dari dua jalur.
- Order REGULAR tanpa completion ledger masih memakai fallback lama.
- Form input borongan generik tidak lagi menampilkan order PROJECT.

Perhatian:
- Bila order REGULAR sudah memiliki satu atau lebih completion ledger Jahit, payroll hanya menghitung batch yang tercatat. Batch sisa harus dilaporkan kemudian; sistem tidak otomatis membayar seluruh qty order.
- Sinkronisasi masih dilakukan per karyawan Jahit seperti UI lama. Alokasi order reguler legacy masih mengikuti aturan lama dan belum merupakan assignment per penjahit.
- Divisi Sablon belum masuk ke refactor agregasi ini.
- SQL unified source masih draft dan wajib diuji pada staging setelah tiga draft prasyarat.
- Belum dilakukan uji runtime terhadap Supabase atau browser; tidak ada SQL dijalankan, tidak ada data produksi dibaca/ditulis pada tahap ini, dan tidak ada perubahan pada `main`.


## 16. Integrasi operasional komponen jahit Project Order — 3 Desember 2026

UI `view-daftar-pengerjaan` kini menyediakan panel Project Order Jahit untuk peran Owner, CS, dan Produksi. Owner dapat mengelola master tarif; Owner/CS dapat membuat komponen serta assignment; Owner/Produksi dapat mencatat completion.

Completion batch otomatis menghasilkan `project_order_payroll_sources` melalui trigger setelah insert. Fungsi trigger berjalan sebagai `SECURITY DEFINER` dengan `search_path` terbatas karena Produksi tidak memiliki hak tulis langsung ke tabel payroll source. Satu `completion_id` hanya dapat menghasilkan satu source; retry tidak menggandakan upah. Jika tidak ada periode payroll OPEN yang meliputi tanggal completion, insert completion ditolak agar hasil kerja tidak tercatat tanpa periode payroll.

Payroll Jahit tetap disinkronkan melalui `syncJahitPayroll()` per karyawan. Fungsi tersebut menggabungkan sumber REGULAR dan PROJECT, menjaga `paid_amount` berdasarkan histori pembayaran, dan tidak mengubah `payroll_payments`.

Pengujian CI memakai PostgreSQL 16 disposable dan fixture skema inti minimal. Cakupan meliputi penerapan dan penerapan ulang empat draft SQL, RLS (CS tidak dapat mengubah tarif; Produksi dapat melaporkan completion), assignment over-allocation, completion over-allocation, payroll source otomatis/idempoten, snapshot tarif tidak berubah saat master tarif diperbarui, penolakan order PROJECT pada generic ledger, serta agregasi sumber gabungan. Ini belum menggantikan uji integrasi Supabase Auth/RLS/PostgREST dan uji browser pada lingkungan staging.
