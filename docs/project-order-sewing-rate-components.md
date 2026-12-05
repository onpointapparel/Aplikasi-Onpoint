# Project Order — Konsep Tarif Borongan Jahit per Jenis Produk dan Komponen

Status: konsep bisnis dan rancangan integrasi; belum diterapkan ke database atau aplikasi produksi.
Branch: `feature/project-order`
Tanggal: 30 November 2026

## 1. Tujuan

Project Order harus mendukung tarif borongan jahit yang berbeda menurut tingkat kesulitan produk. Jersey memiliki tarif jahit lebih tinggi daripada kaos biasa karena konstruksi dan detail jahitnya lebih kompleks. Jika jersey dipesan satu stel dengan celana, atasan jersey dan celana dicatat sebagai komponen terpisah sehingga masing-masing mempunyai qty dan tarif per potong.

Konsep ini juga harus menjaga agar order, SPK, monitoring produksi, dan payroll tetap memakai sumber data yang sama serta tidak menghitung kuantitas atau upah dua kali.

## 2. Struktur data transaksi

Satu Project Order tetap menjadi satu transaksi induk pada `orders` dengan `order_type = PROJECT`. Di dalamnya terdapat satu atau lebih produk. Produk dapat terdiri dari beberapa komponen jahit.

Contoh struktur:
- Project: Jersey Turnamen Garuda FC
  - Produk/Stel: Jersey Futsal
    - Komponen 1: Atasan jersey — 100 pcs
    - Komponen 2: Celana jersey — 100 pcs
  - Produk: Kaos official — 50 pcs

Penting: satu stel jersey + celana tidak disimpan sebagai satu baris qty 100 untuk payroll jahit. Ia mempunyai dua komponen jahit: 100 atasan dan 100 celana. Total komponen yang dibayar borongan menjadi 200 potong. Jumlah stel yang dipesan tetap 100 stel dan tidak boleh disamakan dengan total komponen.

## 3. Tarif jahit berdasarkan komponen

Tarif disimpan pada level komponen produk, bukan hanya pada level Project Order atau pelanggan.

Field konseptual per komponen:
- `component_name`: Atasan Jersey / Celana Jersey / Kaos / Hoodie / lainnya.
- `component_type`: TOP / BOTTOM / SINGLE / OTHER.
- `sewing_rate_per_piece`: tarif borongan per potong untuk komponen ini.
- `sewing_qty`: jumlah potong yang memenuhi aturan payroll.
- `sewing_amount`: `sewing_qty × sewing_rate_per_piece`.
- `sewing_eligible`: apakah komponen ini dihitung untuk borongan jahit.
- `rate_source`: DEFAULT / OVERRIDE, untuk membedakan tarif standar dan tarif yang disepakati khusus.

Tarif jersey atasan, celana jersey, kaos biasa, hoodie, dan komponen lain dapat berbeda. Jangan mengunci nominal tarif dalam kode. Hanya Owner yang dapat mengatur atau mengubah tarif. CS dapat memilih komponen dan tarif aktif yang telah disediakan, tetapi tidak dapat mengedit nominal. Setiap transaksi menyimpan snapshot tarif agar perubahan tarif standar di masa depan tidak mengubah order lama.

## 4. Aturan kuantitas dan bonus

Aturan yang sudah dikonfirmasi owner: semua pcs termasuk bonus dihitung sebagai borongan jahit.

Untuk setiap komponen:
`sewing_qty = paid_qty + bonus_qty`

Contoh 100 stel jersey + celana:
- Atasan: 95 berbayar + 5 bonus = 100 potong.
- Celana: 95 berbayar + 5 bonus = 100 potong.
- Total komponen jahit = 200 potong.

Jika tarif atasan dan celana berbeda:
- Upah atasan = 100 × tarif atasan.
- Upah celana = 100 × tarif celana.
- Total upah jahit project = penjumlahan kedua komponen.

Bonus dihitung pada komponen terkait. Jangan menggandakan bonus stel secara otomatis ke komponen atasan dan celana tanpa memastikan bonus yang dijanjikan memang berupa satu stel lengkap. Form harus mengizinkan qty bonus per komponen dan memberikan peringatan jika komposisi stel tidak seimbang.

## 5. Relasi ukuran dan kuantitas

Setiap komponen memiliki breakdown ukuran sendiri. Contoh:
- Atasan jersey: S 10, M 30, L 40, XL 20.
- Celana jersey: S 10, M 30, L 40, XL 20.

Sistem perlu memvalidasi kesesuaian pasangan ukuran jika pelanggan memesan stel. Perbedaan jumlah ukuran harus diizinkan hanya jika CS mengonfirmasi bahwa komponen memang dipesan terpisah atau ada ketidakseimbangan yang disengaja.

Saran form:
1. Pilih mode: Satuan / Satu Stel.
2. Jika Satu Stel, tambahkan komponen (Atasan, Celana) secara otomatis.
3. Masukkan qty dan ukuran untuk setiap komponen.
4. Atur bonus per komponen.
5. Sistem menghitung total stel, total potong jahit, dan estimasi upah secara terpisah.

## 6. Alur integrasi antar modul

### Form Project Order
- CS memilih jenis produk dan mode satuan/stel.
- Komponen jahit terbentuk sesuai produk.
- Tarif per komponen diambil dari konfigurasi tarif standar yang dikelola Owner.
- CS tidak dapat mengubah nominal tarif atau melakukan override.
- Jika ada pengecualian harga borongan, Owner melakukan perubahan/approval dengan alasan yang tercatat.
- Sistem menyimpan snapshot tarif dan kuantitas komponen.

### SPK
SPK tetap satu dokumen untuk satu Project Order, dengan satu section per produk dan subbagian per komponen.
Setiap komponen menampilkan spesifikasi, bahan, teknik aplikasi, desain, ukuran, qty berbayar, qty bonus, total potong, serta tarif borongan sebagai informasi internal produksi (opsional untuk dicetak pada salinan internal).
SPK harus membedakan:
- Total stel pesanan.
- Total unit produk.
- Total potong jahit.

### Monitoring produksi
- Status tetap dapat dipantau per produk.
- Jika proses atasan dan celana dikerjakan pada tahap berbeda, status komponen dapat dipecah per komponen; jika belum diperlukan, status produk menjadi ringkasan dari komponen.
- Penyelesaian jahit per komponen perlu mencatat tanggal selesai yang menjadi dasar payroll, bukan tanggal edit order terakhir.

### Payroll / Borongan Jahit
- Sumber payroll adalah komponen yang sudah dinyatakan selesai jahit atau tahap final yang disetujui.
- Payroll menghitung tiap komponen dengan snapshot tarifnya sendiri.
- Semua qty termasuk bonus masuk hitungan.
- Ledger sumber payroll menyimpan `source_type`, `source_id`, `period_id`, `employee_id`, `division`, `qty`, `rate`, `amount`, dan `completed_at`.
- Kunci unik harus mencegah komponen yang sama dihitung dua kali pada periode dan karyawan yang sama.
- Jika satu komponen dikerjakan beberapa penjahit, sistem harus mendukung alokasi qty per karyawan; total alokasi tidak boleh melebihi qty komponen yang selesai.
- Rekap payroll lama tetap dipakai sebagai ringkasan, tetapi nilainya dihitung dari detail ledger, bukan penambahan buta.

### Keuangan
- Harga jual atasan dan celana dapat dipisahkan bila memang dijual terpisah; jika dijual sebagai satu stel, harga jual paket tetap dapat disimpan di level produk/paket.
- Biaya jahit internal dihitung dari komponen dan tarif borongan.
- Jangan membuat pembayaran pelanggan kedua. DP dan pelunasan tetap dicatat satu kali pada parent `orders` di tabel `payments`.
- Payroll adalah biaya operasional/produksi internal, bukan pembayaran pelanggan dan bukan penambahan omset.

## 7. Contoh ilustrasi (bukan tarif final)

Misal 100 stel jersey:
- 100 atasan jersey × Rp7.000 = Rp700.000.
- 100 celana jersey × Rp5.000 = Rp500.000.
- Total potong jahit = 200.
- Total borongan = Rp1.200.000.

Jika 5 stel bonus termasuk dalam 100 stel tersebut, bonus tetap masuk dalam qty atasan dan celana sesuai komposisi bonus yang disetujui. Tarif di atas hanya contoh untuk menunjukkan cara hitung, bukan rekomendasi atau tarif baku ONPOINT.

## 8. Konfigurasi tarif yang disarankan

Buat master tarif borongan jahit yang dapat diatur Owner:
- Jenis produk / kategori.
- Komponen.
- Tarif per potong.
- Tanggal mulai berlaku.
- Status aktif.
- Catatan tingkat kesulitan.

Ketika order dibuat, sistem menyalin tarif aktif ke detail komponen sebagai snapshot. Mengubah master tarif tidak mengubah transaksi yang sudah dibuat atau payroll yang sudah ditutup.

## 9. Validasi dan pengamanan

1. Total qty produk/paket harus dapat ditelusuri ke qty komponen.
2. Qty atasan dan celana untuk mode stel harus seimbang, kecuali ada override dengan alasan.
3. Bonus dicatat per komponen dan dihitung satu kali.
4. Qty payroll tidak boleh melebihi qty komponen yang selesai jahit.
5. Tarif pada transaksi lama tidak berubah saat master tarif diperbarui.
6. Re-sync payroll tidak boleh menggandakan qty atau nominal.
7. Komponen yang sudah masuk payroll periode tertutup tidak boleh berubah tanpa prosedur koreksi/audit.
8. Regular Order tetap memakai alur dan tarif lama sampai integrasi terpisah disetujui.

## 10. Keputusan owner yang sudah dikonfirmasi (30 November 2026)

1. Satu komponen boleh dibagi ke beberapa penjahit.
2. Qty masuk perhitungan borongan ketika proses jahit komponen dinyatakan selesai, tidak perlu menunggu QC & Packing.
3. Hanya Owner yang boleh membuat atau mengubah master tarif borongan.
4. Semua pcs termasuk bonus dihitung, tetapi bonus harus tercatat pada komponen yang benar.
5. CS dapat memilih komponen/produk dalam order, tetapi tidak dapat mengubah tarif. Jika diperlukan pengecualian tarif, Owner yang mengubah/menyetujui melalui kontrol khusus dan alasan perubahan tercatat.

## 11. Rancangan detail alokasi penjahit

Setiap komponen mempunyai target qty jahit. Owner/Produksi yang berwenang membagi target tersebut ke beberapa penjahit. Contoh:
- Atasan jersey total 100 pcs: Penjahit A 60 pcs, Penjahit B 40 pcs.
- Celana jersey total 100 pcs: Penjahit A 30 pcs, Penjahit C 70 pcs.

Sistem harus membedakan:
- `assigned_qty`: target yang dialokasikan kepada penjahit.
- `completed_qty`: jumlah yang benar-benar selesai dijahit.
- `payroll_qty`: jumlah selesai yang sudah masuk perhitungan borongan.

Validasi:
- Total assigned_qty untuk satu komponen tidak boleh melebihi target qty komponen.
- Total completed_qty seorang penjahit tidak boleh melebihi assigned_qty-nya.
- Total completed_qty semua penjahit tidak boleh melebihi qty komponen.
- Jika pekerjaan dibagi ulang, catat perubahan alokasi dan jangan menghapus riwayat pekerjaan yang sudah selesai.
- Hanya qty yang ditandai selesai jahit yang menjadi sumber payroll. Qty yang masih dikerjakan atau menunggu jahit tidak dihitung.
- Jika penyelesaian dilakukan bertahap, setiap batch selesai menyimpan tanggal/waktu dan qty, sehingga dapat masuk periode payroll yang benar.

## 12. Model data lanjutan yang direkomendasikan

Selain tabel produk dan ukuran pada draft awal, rancangan implementasi memerlukan:
- `project_order_sewing_components`: komponen jahit per produk (atasan, celana, dan komponen lain), ukuran, qty berbayar/bonus, tarif snapshot, dan status jahit.
- `sewing_rate_catalog`: master tarif per jenis komponen, tarif aktif, masa berlaku, dan catatan tingkat kesulitan. Hak ubah hanya Owner.
- `project_order_sewing_assignments`: alokasi target qty per penjahit dan komponen.
- `project_order_sewing_completions`: batch qty selesai jahit per alokasi, penjahit, dan timestamp.
- `project_order_payroll_sources`: sumber payroll per completion batch, periode, karyawan, divisi, qty, rate, amount, dengan unique key untuk mencegah duplikasi.

Keterkaitan:
`Project Order → Product → Sewing Component → Assignment → Completion Batch → Payroll Source → Payroll Summary`

Nominal tarif di master dan snapshot tidak boleh diedit oleh CS. Snapshot transaksi tidak berubah jika Owner memperbarui master tarif untuk pesanan baru. Perubahan tarif pada order berjalan harus menggunakan tindakan Owner yang tercatat di audit log, sebelum sumber payroll dibuat.

## 13. Keamanan dan audit

- RLS master tarif: Owner boleh SELECT/INSERT/UPDATE/disable; CS dan Produksi hanya boleh membaca tarif aktif yang dibutuhkan form.
- RLS alokasi: akses sesuai role yang disetujui; CS tidak boleh mengubah tarif.
- RLS completion: Produksi dapat melaporkan hasil selesai jahit sesuai hak akses; Owner dapat koreksi dengan audit.
- Payroll sources tidak boleh diubah CS; Owner/payroll role yang berwenang melakukan koreksi.
- Jangan menambah payroll ke tabel ringkasan dengan increment langsung. Upsert source idempotent lalu hitung ulang ringkasan dari sumber.
- Tidak boleh ada trigger atau fungsi yang memberi hak update tarif ke role selain Owner.

Dokumen ini menetapkan struktur dan rumus, bukan nominal tarif. Belum ada perubahan database atau aplikasi produksi yang dilakukan.
