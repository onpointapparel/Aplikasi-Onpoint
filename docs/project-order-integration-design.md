# Project Order — Rancangan Integrasi (Draft)

Status: rancangan teknis; belum diterapkan ke database atau aplikasi produksi.

## Tujuan dan keputusan yang sudah disepakati

- Project Order adalah jenis input order alternatif untuk pesanan total minimal 100 pcs.
- Satu project adalah satu transaksi utama pada sistem ONPOINT.
- Satu project dapat memuat beberapa jenis produk, masing-masing dengan spesifikasi, ukuran/qty, bahan, metode aplikasi, harga, file desain, dan status produksi sendiri.
- Project tetap memakai pelanggan, invoice, pembayaran, dan laporan keuangan utama.
- Setiap pembayaran dicatat satu kali pada tabel pembayaran utama dengan satu `order_id`.
- Data rincian produk harus dapat dicetak ke SPK dan dipantau pada sistem produksi.
- Data produksi yang selesai harus dapat menjadi sumber perhitungan gaji borongan tanpa menghitung qty dua kali.

## Temuan dari implementasi saat ini

1. `orders` adalah induk transaksi. Kolomnya memuat identitas pelanggan, status order, deadline, DP, total qty, total harga, dan ringkasan bahan/metode sablon.
2. `order_items` saat ini berisi baris ukuran: kategori, ukuran, lengan, qty, harga, subtotal, dan bonus. Bukan daftar jenis produk yang berdiri sendiri.
3. `payments.order_id` menghubungkan seluruh transaksi pembayaran dengan satu order. Alur ini harus dipertahankan.
4. Form reguler menyimpan spesifikasi kain dan sablon pada tingkat order, sedangkan baris ukuran disimpan di `order_items`.
5. Status produksi reguler disimpan di `orders.status` dan dipilih pada tingkat order.
6. Sinkronisasi gaji Jahit sekarang mengumpulkan qty dari order berstatus `QC & Packing` atau `Selesai / Lunas` dalam periode berdasarkan tanggal update order. Ini belum cukup rinci untuk project multi-produk.
7. Gaji Sablon saat ini dicatat manual dan menambahkan qty ke snapshot karyawan/periode.

## Model data yang disarankan

### Tetap gunakan tabel utama

- `orders`: satu baris untuk satu transaksi reguler atau satu Project Order. Tambahkan penanda jenis order (misalnya `order_type` dengan nilai `REGULAR` / `PROJECT`) setelah pemeriksaan kompatibilitas.
- `customers`: gunakan pelanggan yang sama.
- `payments`: tetap satu sumber pembayaran, dengan `order_id` menunjuk ke induk order.
- `expenses` dan laporan keuangan: tetap memakai jalur yang ada; jangan membuat pemasukan project terpisah yang kemudian dijumlahkan lagi.

### Tambahan khusus Project Order

Buat tabel `project_order_products` untuk daftar jenis produk di dalam satu order:

- `product_id` (primary key)
- `order_id` (relasi ke `orders.order_id`)
- `product_name` / jenis produk (contoh: Jersey, Hoodie, Kaos)
- `fabric`, `print_method`, `color`, `specifications`
- `design_file_url` atau referensi file desain
- `qty_total`, `unit_price`, `subtotal`
- `production_status`, `sort_order`, `created_at`, `updated_at`

Buat tabel `project_order_product_sizes` untuk rincian ukuran per produk:

- `product_size_id` (primary key)
- `product_id` (relasi ke `project_order_products.product_id`)
- `category`, `size`, `sleeve`, `qty`
- `unit_price`, `subtotal`, `bonus`

Nama tabel dan tipe kolom masih usulan. Constraint, indeks, RLS, dan format ID ditetapkan setelah audit lengkap dan sebelum migrasi.

## Aturan integrasi

1. Satu Project Order = satu row di `orders`; jumlah order dashboard tidak boleh dihitung dari jumlah produk.
2. Total qty dan total harga induk dihitung dari seluruh produk/ukuran. Nilai ini menjadi ringkasan order utama.
3. Invoice dan pembayaran tetap menunjuk ke `orders.order_id`. Jangan menyalin pembayaran ke tabel project.
4. SPK Project Order menampilkan satu induk order dan semua produk beserta rincian ukuran/spec masing-masing.
5. Monitoring produksi menampilkan status per produk. Status project/induk hanya ringkasan agregat dan tidak boleh menimpa status produk.
6. Order reguler tetap menggunakan jalur lama selama modul Project Order diuji.
7. Payroll Jahit/Sablon perlu memakai sumber produksi yang jelas dan idempotent. Jangan sekadar menambahkan total qty project ke perhitungan lama, karena itu berisiko menghitung qty yang sama dua kali.
8. Untuk payroll, rancangan lanjutan perlu menyimpan jejak sumber qty per order/produk, periode, divisi, dan karyawan. Snapshot payroll yang sudah dibayar tidak boleh berubah diam-diam ketika data produksi diedit.

## Status produksi per produk (usulan awal)

- Menunggu Desain
- Desain Disetujui
- Persiapan Produksi
- Proses Produksi
- Quality Control
- Selesai
- Dikirim / Diambil

Status dan perpindahan final harus diselaraskan dengan tahapan produksi ONPOINT yang sudah berjalan.

## Tahapan implementasi yang aman

1. Selesaikan audit pemetaan SPK, produksi, normalisasi order, dashboard, dan keuangan.
2. Finalisasi ERD dan aturan hitung total/qty serta status agregat.
3. Buat file migrasi SQL draft di branch fitur saja; jangan jalankan di Supabase produksi.
4. Bangun form Project Order dan detail project di branch fitur.
5. Integrasikan SPK dan monitoring produksi.
6. Bangun sumber payroll yang dapat diaudit dan mencegah duplikasi.
7. Uji skenario end-to-end dengan data dummy: project 100+ pcs, beberapa produk, DP/cicilan, perubahan status parsial, SPK, payroll, dan rekonsiliasi dashboard/keuangan.
8. Setelah hasil uji disetujui, baru rencanakan penerapan ke lingkungan yang aman. Produksi hanya setelah persetujuan eksplisit dan backup.

## Belum dilakukan

- Tidak ada SQL yang dijalankan untuk mengubah struktur atau isi database.
- Tidak ada perubahan pada `main`.
- Belum ada perubahan pada form reguler, SPK, produksi, pembayaran, atau payroll.


## Update audit keamanan dan database (30 November 2026)

Audit baca-saja pada database ONPOINT aktif mengonfirmasi:
- `public.users` memakai `auth_user_id` (UUID) dan role `owner`, `cs`, `produksi`.
- `orders.order_id`, `employees.employee_id`, `payroll_periods.period_id`, dan `payroll_items.payroll_item_id` bertipe text.
- `payroll_items` memiliki unique key `(period_id, employee_id)`; karena itu payroll proyek harus digabung dalam satu rekap karyawan/periode, bukan dibuat sebagai baris rekap terpisah.
- Tabel payroll existing sudah memiliki FK ke employee, periode, dan pembayaran gaji.

Revisi draft SQL:
- Helper role mengambil peran dari `public.users.auth_user_id = auth.uid()` dan hanya mengakui akun aktif.
- RLS ditambahkan pada seluruh tabel Project Order baru.
- Tarif jahit hanya dapat dikelola Owner.
- CS/Owner mengelola spesifikasi dan pembagian pekerjaan; Produksi/Owner melaporkan batch penyelesaian.
- Payroll source hanya dapat dibaca/ditulis Owner.
- Trigger mengunci baris komponen/assignment untuk mencegah alokasi dan hasil jahit melebihi target saat ada transaksi bersamaan.
- Payroll views menggunakan `security_invoker = true` agar RLS tabel sumber tetap berlaku.

Catatan:
- Kebijakan RLS existing pada tabel reguler (orders, order_items, payments, dan payroll) tidak diubah oleh draft ini.
- SQL masih berupa draft GitHub. Belum ada DDL/DML dijalankan pada Supabase.
- Sebelum penerapan, perlu pemeriksaan sintaks/kompatibilitas versi PostgreSQL, pengujian role per role, uji trigger konkurensi, dan backup database.
- Jangan jalankan base draft dan payroll bridge terpisah secara manual tanpa urutan; bridge bergantung pada tabel dari base draft.


## Pemeriksaan lanjutan (30 November 2026)

### Hasil pemeriksaan statis

- Memperbaiki delimiter dollar-quote PostgreSQL yang tidak valid pada helper role di base schema draft dan blok pemeriksaan FK assignment pada payroll bridge draft.
- Mencocokkan nama kolom payroll dengan database aktif melalui query baca-saja: `employees.name`, `payroll_periods.start_date/end_date/status`, serta kolom ringkasan `payroll_items` tersedia.
- Status periode payroll yang ditemukan pada data aktif adalah `OPEN` dan `CLOSED`; validasi bridge memakai status `OPEN` untuk periode yang masih dapat menerima batch.
- PostgreSQL aktif adalah versi 17.6; opsi view `security_invoker` didukung.
- Pemeriksaan `index.html` menunjukkan bagian payroll sudah memiliki pembacaan ledger Project Order dan tampilan rincian view. Namun belum ditemukan operasi CRUD frontend untuk `project_order_products`, `project_order_product_sizes`, `project_order_sewing_components`, `project_order_sewing_assignments`, atau `project_order_sewing_completions`. Artinya form Project Order dan alur pencatatan produksi/jahit belum terhubung ke tabel baru.
- Karena belum ada alur pembuatan completion dan payroll source dari UI, integrasi payroll yang ada belum dapat dipakai end-to-end. Payroll bridge masih perlu rancangan tindakan Owner untuk memasukkan batch completion ke payroll source secara aman, dan proses laporan Produksi harus dibatasi sesuai RLS.
- Pemeriksaan ini bersifat statis dan baca-saja. Tidak ada SQL perubahan, data insert/update/delete, atau deployment produksi.

### Gerbang sebelum migrasi

1. Selesaikan CRUD Project Order dan validasi total produk/ukuran terhadap induk order.
2. Hubungkan status produksi per produk dan SPK tanpa mengubah alur order reguler.
3. Bangun alur pembagian penjahit, pelaporan completion batch, dan pembuatan payroll source yang otoritatif.
4. Uji payroll gabungan reguler + Project Order, termasuk karyawan lebih dari satu, pembayaran sebagian, dan periode tertutup.
5. Uji RLS sebagai Owner, CS, dan Produksi; uji transaksi bersamaan untuk trigger kuantitas.
6. Baru susun paket migrasi, backup, rollback, dan minta persetujuan eksplisit sebelum perubahan database utama.


## Implementasi form Project Order (1 Desember 2026)

- Menambahkan pilihan mode Order Reguler / Project Order pada halaman input order; form reguler tetap dipertahankan.
- Form Project Order menerima beberapa produk dalam satu order induk, masing-masing dengan bahan, metode aplikasi, warna, spesifikasi, ukuran, qty, harga, dan penanda bonus.
- Validasi total minimum 100 pcs diterapkan pada total seluruh produk.
- Jalur cloud baru `saveProjectOrder` menyimpan satu row `orders` bertipe PROJECT, lalu upsert rincian produk dan rincian ukuran pada tabel khusus Project Order.
- ID produk dan ukuran dibangkitkan di sisi klien dan ikut dikirim ulang pada antrean sync sehingga operasi upsert dapat diulang dengan ID yang sama.
- Form menolak penyimpanan bila Supabase tidak dikonfigurasi atau sesi login tidak aktif.
- Penyimpanan saat ini menggunakan beberapa request berurutan, bukan transaksi database atomik. Jika request setelah penyimpanan induk gagal, induk/produk dapat sudah tersimpan sebagian; pesan error cloud harus diperiksa dan data dapat disinkronkan ulang menggunakan ID yang sama.
- Belum tersedia edit/hapus Project Order, pengelolaan komponen jahit/assignment dari UI, integrasi SPK/monitoring produksi, atau payroll end-to-end.
- Belum ada SQL yang dijalankan. Form hanya dapat menyimpan setelah draft skema Project Order diterapkan dengan persetujuan eksplisit dan tabel tersedia.

## Pemuatan ulang rincian Project Order (1 Desember 2026)

- Proses bootstrap aplikasi sekarang membaca `project_order_products` dan `project_order_product_sizes` bersama data order utama.
- Normalisasi order membentuk properti `projectProducts` per induk order, termasuk bahan, metode aplikasi, warna, spesifikasi, file desain, status produksi, harga, subtotal, dan rincian ukuran/bonus.
- Untuk kompatibilitas ringkasan lama, properti `sizes` pada Project Order juga dibentuk dari seluruh ukuran produk. Rincian per produk tetap tersedia terpisah di `projectProducts` agar tidak kehilangan konteks produk.
- Jika dua tabel detail Project Order belum tersedia (kode PostgREST `PGRST205` atau PostgreSQL `42P01`), bootstrap tetap dapat memuat data reguler dan mencatat peringatan; error lain tetap menghentikan bootstrap.
- Perubahan ini hanya berada di branch `feature/project-order`; tidak ada perubahan pada `main`, Supabase, atau data produksi.
- Template invoice dan SPK sekarang menampilkan nama produk Project Order pada setiap rincian ukuran, termasuk item bonus. Data nama produk ikut dipertahankan saat normalisasi bootstrap ke state aplikasi.
- Tampilan cetak belum menampilkan seluruh atribut produk (misalnya kain, metode aplikasi, warna, dan spesifikasi) sebagai blok spesifikasi tersendiri; itu masih perlu ditambahkan sebelum dianggap final.
- Belum dilakukan uji browser maupun end-to-end.

## Penyempurnaan invoice dan SPK Project Order (1 Desember 2026)

- Invoice kini memiliki bagian “Spesifikasi per Produk” sebelum tabel tagihan. Setiap produk menampilkan nama, total qty, bahan, metode aplikasi, warna, spesifikasi, status produksi, serta ringkasan ukuran berbayar dan bonus.
- SPK kini memiliki bagian “Spesifikasi Setiap Produk” sebelum rincian ukuran. Setiap produk menampilkan nama, total qty, bahan, metode aplikasi, warna, spesifikasi, dan status produksi.
- Rincian ukuran pada tabel invoice dan kartu SPK tetap menampilkan nama produk, sehingga identitas produk terjaga pada ringkasan dan rincian.
- Nilai teks dari nama/spesifikasi produk di-escape sebelum dirender ke HTML pada blok spesifikasi baru.
- Total tagihan dan alur order reguler tidak diubah oleh penambahan blok ini.
- Belum dilakukan uji browser/print PDF atau end-to-end. Perlu uji dengan Project Order multi-produk yang mencakup produk berbeda, ukuran berbayar, bonus, dan spesifikasi kosong sebelum merge/deploy.
