# Pengambilan Kelilingku: implementasi dan aktivasi

## Radius, Kapasitas, dan Waktu Pengambilan

Jalankan `supabase/pickup-service-limits.sql` setelah `pickup-cod-progress.sql`. Aturan ini berlaku untuk pesanan yang dibuat setelah migrasi.

- Jarak garis lurus dari posisi terbaru pedagang ke titik pengambilan dibatasi 500 m untuk pejalan kaki dan gerobak, 1 km untuk sepeda, serta 2 km untuk kendaraan bermotor. Jika mobilitas belum diisi, batasnya 500 m. Pedagang dapat menetapkan radius yang lebih kecil di profil. Penyaringan jarak pada peta berjalan terpisah.
- Pelanggan yang mengambil sendiri bisa mengusulkan titik dari GPS. Jika GPS dilewati atau tidak tersedia, sistem memakai posisi pedagang saat pemesanan. Kurir mandiri juga mengambil di titik pedagang. Sistem memeriksa kembali jarak ketika pedagang menerima pesanan.
- Pedagang dapat menerima hingga tiga pesanan sekaligus pada satu titik henti. Titik-titik pengambilan dalam kelompok berjarak maksimal 50 m satu sama lain dan berbagi batas 10 menit sejak pesanan pertama diterima.
- Setelah batas waktu, pedagang dapat mengakhiri pengambilan COD yang belum dibayar dan melepas cadangan stok. Pembayaran non-COD yang terlambat diselesaikan melalui koordinasi. Angka tersebut adalah pengaturan awal untuk diuji bersama pedagang.

## Progres Utama Dan COD

Jalankan `supabase/pickup-cod-progress.sql` setelah `pickup-simple-handover.sql`, sebelum deploy pembaruan ini. Pedagang pickup tidak lagi memiliki tombol konfirmasi COD terpisah. Pada status siap, tombol Selesaikan pesanan berada di bagian progres utama. Konfirmasi terakhir secara eksplisit menyatakan barang sudah diserahkan dan uang diterima. Satu RPC mengunci pesanan, mencatat COD lunas, lalu menyelesaikan pesanan dalam transaksi yang sama; kegagalan membatalkan seluruh perubahan. Pengulangan tidak mengurangi stok dua kali. Pembayaran non-tunai tetap harus diperiksa terlebih dahulu; pesanan legacy mempertahankan alur lamanya.

## Checkout Ringkas

Checkout baru memakai `asap` tanpa jadwal. Jika pelanggan memilih mengusulkan lokasi, browser membaca GPS satu kali saat permintaan dikirim. Server memeriksa jarak usulan dan menetapkan posisi pedagang sebagai titik pengambilan saat koordinat pelanggan kosong atau pelanggan memilih kurir. Pengambilan dapat dikoordinasikan lewat chat.

## Pembaruan 17 September: Tanpa Kode

Persyaratan kode sudah dihapus. Pedagang memilih **Selesaikan pesanan**, lalu mengonfirmasi serah terima. Pelanggan tidak perlu mencari kode. Nama kurir opsional, sedangkan ambil sendiri memakai nama pelanggan. Status harus siap diambil; pembayaran non-COD harus lunas terlebih dahulu, sedangkan COD dilunasi atomik oleh RPC penyelesaian. Penyelesaian hanya oleh pedagang pemilik yang aktif, waktu serah terima dicatat, dan stok berkurang satu kali.

Untuk upgrade dari alur berkode, terapkan `pickup-simple-handover.sql`, lalu `pickup-cod-progress.sql`. Untuk instalasi baru, keduanya dijalankan setelah `pickup-flow.sql`. Jika sudah diterapkan, jangan mengulangnya hanya untuk refactor frontend. Jangan menjalankan ulang `pickup-flow.sql` setelahnya. Tabel kode lama hanya dipertahankan sebagai kompatibilitas internal checkout; akses kode dari browser dicabut.

Uji dua perangkat: pesanan ready non-COD yang belum lunas tidak dapat selesai; COD dapat diselesaikan melalui konfirmasi barang dan uang sudah diterima. Memilih Belum tidak mengubah status; pelanggan tidak memiliki tombol penyelesaian. Pengulangan penyelesaian tidak boleh mengurangi stok dua kali. Tes lokal keadaan terbaru adalah `supabase/tests/pickup-cod-progress.sql`, bukan tes keadaan sebelum migrasi.

Diperbarui 16 Oktober 2026. Kontrak database dan 18 pemeriksaan API/browser pada Supabase terhubung sudah lulus dengan akun QA yang kemudian dibersihkan. UAT dua perangkat fisik dan deployment frontend terbaru masih terpisah; lihat [laporan refactor](./architecture-refactor.md) dan [gerbang rilis](./release-readiness.md).

## Alur yang berlaku

Pesanan baru menggunakan `service_flow = pickup_v1`. Pelanggan memilih ambil sendiri (`self_pickup`) atau kurir yang dipesan pelanggan di aplikasi lain (`customer_courier`). Kurir eksternal bukan akun Kelilingku. Tidak ada integrasi ojol, perhitungan ongkir, pembayaran kurir, atau pelacakan pengemudi. Total checkout hanya harga barang.

| Tahap | Pelanggan | Pedagang |
| --- | --- | --- |
| Menunggu persetujuan (`pending`) | Memilih ambil sendiri atau kurir mandiri; boleh membatalkan | Memeriksa stok dan cara pengambilan; menerima atau menolak |
| Disetujui (`accepted`) | Menunggu barang siap; boleh konfirmasi pembayaran non-tunai | Menyiapkan barang; memeriksa pembayaran; menandai siap diambil |
| Siap diambil (`ready`) | Datang sendiri atau memesan kurir eksternal; nama kurir opsional | Memastikan barang dan pembayaran diterima, lalu menyelesaikan dari progres utama tanpa kode |
| Selesai (`completed`) | Melihat riwayat dan memberi ulasan | Stok barang berkurang satu kali sesuai jumlah pesanan |

Untuk pesanan baru, titik peta ditetapkan saat permintaan dibuat. Pelanggan dapat membatalkan permintaan yang masih menunggu persetujuan. Untuk COD yang belum dibayar, pedagang dapat mengakhiri pengambilan setelah batas waktu. Penyelesaian pesanan menandakan barang sudah diserahkan.

Pembayaran non-tunai baru dikonfirmasi setelah persetujuan. Tombol pelanggan bukan bukti otomatis dana masuk: pedagang tetap memeriksa QRIS/rekening/e-wallet. COD dikonfirmasi saat barang siap dan dana diterima. Untuk kurir, pelanggan dan pedagang menyepakati pembayaran barang melalui chat; pembayaran jasa kurir tetap di luar website.

## Aturan Data

- `create_pickup_order` memeriksa pelanggan aktif, pedagang aktif terverifikasi, lokasi segar, cara pengambilan, persetujuan kurir, produk, harga, dan stok. Order, item, cadangan stok, serta kode dibuat dalam satu transaksi database. Jalur INSERT browser dan RPC checkout lama tidak digunakan lagi.
- Stok tersedia untuk dipesan adalah stok fisik dikurangi `reserved_stock`. Selesai mengurangi stok; pembatalan dan penolakan melepas cadangan. Produk tanpa angka stok tetap fleksibel. Mode stok dan penghapusan produk dikunci selama masih ada pesanan aktif. Tombol Habis tidak menghapus stok yang sudah dicadangkan.
- RLS membatasi peserta pesanan. Hak UPDATE dari browser hanya mencakup status dan pembayaran. Field titik serta pengambil menggunakan RPC dengan penguncian baris; field komersial dan bukti serah terima tidak bisa diubah langsung.
- Browser tidak dapat membaca tabel kode. Progres utama memanggil `complete_pickup_order(target_order_id)`; `confirm_pickup_handover` hanya kompatibilitas tanpa PIN. Pengulangan penyelesaian tidak mengurangi stok lagi.
- Lokasi pedagang disembunyikan ketika offline, tidak terverifikasi, dibatasi, atau lebih lama dari dua menit. Offline menghapus lokasi aktif. GPS pelanggan dipakai saat pelanggan memilih mengusulkan titik. Posisi kurir diatur di layanan kurir.
- Mobilitas (`walking`, `pushcart`, `bicycle`, `motor_vehicle`) terpisah dari kategori barang. Profil menyediakan area berjualan, rute deskriptif, dan titik berhenti. Pencarian peta mencakup area/rute dan filter mobilitas.
- Peta pengambilan menampilkan jarak garis lurus dan usia lokasi, bukan estimasi perjalanan. Pembaruan data tidak membuat ulang instance peta atau menghapus draft form. Angka ETA berbasis asumsi kecepatan di pelacakan lama juga dihapus.

Pesanan yang sudah ada tetap `legacy`, dengan jenis meetup/delivery dan urutan status lamanya. Halaman detail memberi label alur lama. Data lama tidak dikonversi menjadi kurir pelanggan atau dipaksakan membutuhkan kode baru.

## Aktivasi Supabase Dan Deployment

1. Pastikan proyek Supabase sudah aktif, bukan paused. Pilih waktu pemeliharaan ketika pengguna tidak sedang checkout. Siapkan backup database dan pastikan cara pemulihannya tersedia. Backup database tidak mencakup isi file Storage, sehingga foto perlu ditangani terpisah. Ikuti [panduan backup resmi Supabase](https://supabase.com/docs/guides/platform/backups).
2. Periksa bahwa database sudah memakai `schema.sql`, `phase1-foundation.sql`, `admin-foundation.sql`, `production-hardening.sql`, lalu `order-payment-guard.sql`. Pada proyek yang selama ini sudah berjalan dengan hardening, jangan mengulang seluruh SQL lama. Jika ragu, periksa fungsi `guard_order_update`, kolom `products.reserved_stock`, dan tabel `order_inventory_settlements` terlebih dahulu. Hentikan aktivasi jika prasyarat belum jelas.
3. Terapkan migrasi yang belum terpasang sesuai urutan `pickup-flow.sql`, `pickup-simple-handover.sql`, `pickup-cod-progress.sql`, dan `pickup-service-limits.sql`. Bila sebuah migrasi gagal, periksa pesan galat sebelum melanjutkan. Gunakan berkas di `supabase/tests` hanya pada basis data pengujian.
4. Jalankan `supabase/pickup-verification.sql`. Semua pemeriksaan boolean harus bernilai true. Hasil ini hanya memeriksa instalasi, bukan membuktikan transaksi antarakun. Jangan menonaktifkan RLS untuk mengatasi error. [RLS dan grants sama-sama menentukan akses](https://supabase.com/docs/guides/database/postgres/row-level-security).
5. Periksa publication `supabase_realtime`: orders, vendors, messages, dan notifications harus ada. Jangan tambahkan `pickup_codes`. Konfigurasi publication mengikuti [panduan Postgres Changes](https://supabase.com/docs/guides/realtime/postgres-changes). Tidak dibutuhkan tabel atau akun kurir baru.
6. Deploy frontend versi kode ini ke Vercel dan backend `server/app.js` ke Render pada jendela pemeliharaan yang sama. Build frontend tetap `npm run build`, hasil `dist`; tidak ada migrasi Next.js. URL Supabase dan publishable key tetap sama. Tidak ada kebutuhan menaruh service-role key di frontend.
7. Pastikan pedagang pengujian telah diverifikasi admin. Migrasi menonaktifkan pedagang yang belum terverifikasi; mereka tidak otomatis mendapat verifikasi. Isi mobilitas, area, rute, titik berhenti, harga, dan metode pembayaran melalui Profil/Produk.
8. Setelah deploy berhasil, buka ulang website/PWA di kedua perangkat agar memakai bundle baru. Aplikasi lama tidak bisa checkout lewat RPC lama setelah migrasi; itu disengaja untuk mencegah pesanan baru dengan alur yang berbeda.
9. Jalankan skenario dua perangkat di bawah. Aktifkan pemakaian lebih luas setelah hasilnya dicatat dan masalah penting ditutup.

Jangan menjalankan ulang SQL migrasi lama setelah `pickup-flow.sql`: migrasi lama akan mengganti kembali aturan status dan grants. Jangan melakukan rollback frontend saja setelah mulai ada pesanan pickup. Jika terjadi gangguan, hentikan checkout baru, periksa log, dan siapkan perbaikan maju; pemulihan backup dapat menghilangkan transaksi setelah waktu backup dan membutuhkan keputusan pengelola.

## Tes Dua Perangkat

Gunakan produk dan akun uji. Jangan mengirim uang nyata untuk simulasi tanpa kesepakatan kedua pihak.

1. Pelanggan menemukan pedagang terverifikasi yang online. Coba pencarian area dan filter mobilitas secara terpisah dari kategori barang.
2. Pilih produk, jumlah, dan cara ambil sendiri. Uji usulan GPS di dalam dan di luar radius serta pilihan memakai titik pedagang.
3. Pastikan pedagang melihat acuan pengambilan yang sama. Untuk pesanan lama yang masih mendukung edit patokan, uji perubahan sebelum diterima dan konflik penerimaan dari halaman lama; jangan melaporkan berhasil bila perubahan belum dikonfirmasi database.
4. Pedagang menerima lalu menandai siap diambil. Pelanggan tidak boleh melompati status, mengubah titik setelah diterima, atau menandai pembayaran sendiri sebagai lunas.
5. Pada COD ready, pilih Selesaikan pesanan. Belum tidak mengubah data; konfirmasi barang/uang diterima melunasi dan menyelesaikan melalui satu RPC. Stok berkurang sesuai jumlah hanya sekali, termasuk saat klik ganda atau mengulang request.
6. Buat pesanan kurir pelanggan. Tanpa persetujuan biaya/pengaturan eksternal, checkout harus ditolak. Tidak ada GPS kurir wajib. Coba transfer manual, konfirmasi pelanggan, pengecekan pedagang, lalu serah terima tanpa kode.
7. Tolak atau batalkan pesanan pending. Cadangan stok kembali tanpa menurunkan stok fisik. Coba dua pelanggan memesan unit terakhir: hanya satu berhasil.
8. Matikan status online, cabut verifikasi, dan coba kondisi lokasi lebih lama dari dua menit. Pelanggan tidak boleh terus melihat marker aktif. Pesanan yang sudah diterima tetap tersedia untuk koordinasi, dengan patokan tertulis dan chat.
9. Ketik draft titik/nama saat pembaruan realtime terjadi. Draft, fokus input, dan zoom peta tidak boleh hilang. Uji jaringan terputus/pulih, foto chat, serta notifikasi order dan pembayaran.
10. Buka pesanan legacy yang belum selesai: label lama terlihat dan status lama tetap bisa diteruskan. Buka histori pickup selesai: tidak ada aksi pembayaran atau serah terima ulang.
11. Terima tiga pesanan yang berdekatan dan periksa bahwa tenggatnya sama. Coba terima pesanan keempat serta pesanan di titik lain. Setelah waktu habis, akhiri satu pesanan COD yang belum dibayar dan periksa cadangan stok.

Catat perangkat, browser, akun/role, langkah, hasil yang diharapkan, hasil aktual, dan bukti. Tes pengembang/simulasi tidak boleh ditulis sebagai wawancara atau UAT pengguna yang sudah dilakukan.

## Pengujian Lokal

`npm run check` menjalankan lint, unit test, parser SQL, build, dan pengecekan sintaks backend. Parser SQL tidak mengeksekusi isi PL/pgSQL atau memeriksa transaksi.

Untuk pengujian transaksi di PostgreSQL lokal, jalankan `supabase/tests/local-bootstrap.sql` pada basis data kosong, lalu terapkan migrasi sesuai [model data](./supabase-data-model.md). Jalankan `supabase/tests/pickup-cod-progress.sql` dan `supabase/tests/pickup-service-limits.sql`. Keduanya menggunakan data uji dan membatalkan transaksi di akhir.

`node scripts/test-pickup-concurrency.mjs` menguji dua checkout simultan dengan koneksi PostgreSQL lokal terpisah. `PSQL_PATH` dapat menunjuk executable psql. Host dan port sengaja dibatasi ke cluster tes lokal. Script membersihkan fixture miliknya, bukan tabel aplikasi produksi.

`npm run check:release` mencakup 132 kombinasi layout/regresi, halaman publik, dan service worker offline/reconnect nyata. Tes tidak login ke production atau menulis data hosted. Playwright sudah menjadi dev dependency; setelah `npm ci`, pasang Chromium dengan `npx playwright install chromium`. Fixture `tests/ui` tidak masuk bundle production. Hasil lokal berada di `test-results/` yang diabaikan Git.

## Batas Sebelum Pemakaian Luas

- Supabase live dan notifikasi lintas browser sudah diuji dengan data QA bersih. Pengujian deployment terbaru, dua perangkat fisik, dan pengambilan lapangan masih harus dilakukan.
- Browser/PWA tidak menjamin GPS berjalan terus di latar belakang. Usia lokasi dan status tidak aktif tetap digunakan.
- Pembayaran dan pengembalian dana ditangani manual. Cadangan stok COD yang terlambat dilepas setelah pedagang mengakhiri pengambilan.
- Klik ganda dicegah pada UI dan stok dijaga transaksi database. Pengulangan checkout baru setelah hasil jaringan tidak jelas belum memiliki kunci idempotensi lintas-reload; periksa daftar pesanan sebelum mengulang permintaan. Penyelesaian serah terima sendiri sudah idempotent.
- Rute deskriptif dan jenis mobilitas diisi pedagang, bukan prediksi rute. Heatmap lama belum dikembangkan menjadi analisis permintaan populasi dan tidak boleh diklaim mewakili seluruh wilayah.
