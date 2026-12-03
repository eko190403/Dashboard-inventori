# Dashboard Inventori

Dashboard Vite yang memakai Supabase Auth dan PostgreSQL. Supabase menjadi sumber data utama; browser hanya menyimpan sesi login dan preferensi tema.

## Pengembangan lokal

1. Salin `.env.example` menjadi `.env.local`, lalu isi URL project Supabase dan **publishable key**. Jangan masukkan secret/service-role key ke frontend atau Git.
2. Jalankan `npm install`.
3. Terapkan `supabase/migrations/20261202211500_inventory_schema.sql` ke project melalui Supabase CLI atau SQL Editor.
4. Di pengaturan Supabase Auth, nonaktifkan pendaftaran publik dan undang akun yang diizinkan. Ini penting karena pengguna yang dapat masuk diberi role `viewer`.
5. Setelah mengundang akun owner, ambil UUID akun di Supabase Auth dan jalankan perintah `UPDATE` yang tersedia sebagai komentar di akhir migration untuk memberi role `owner`.
6. Jalankan `npm run dev`, masuk sebagai owner, lalu impor workbook untuk memasukkan data historis. Data lama di `localStorage` browser tidak disalin otomatis.

Pengguna `viewer` dapat membaca data. Hanya `owner` yang dapat menambahkan data atau membuat koreksi. Setiap minggu berstatus **draf** atau **permanen**. "Simpan data" menyimpan draf yang masih bisa diubah atau dihapus (hapus total, dengan cadangan CSV otomatis). "Simpan permanen" mengunci minggu itu sehingga database menolak perubahan maupun penghapusan. Impor Excel selalu menyimpan sebagai draf dan melewati minggu yang sudah permanen. Fitur ini membutuhkan migration `20261203120000_delete_inventory_week.sql` lalu `20261203140000_draft_and_lock.sql`.

## Kelola akun

Owner dapat menambah akun dan mengubah peran (owner/viewer) melalui menu **⋮ → Kelola akun**. Fitur ini membutuhkan:

1. Migration `supabase/migrations/20261203100000_user_management.sql` (fungsi `list_users` dan `set_user_role`).
2. Edge Function dari `supabase/functions/create-user/index.ts` (di project ini terpasang dengan nama `bright-service`; jika nama berbeda, ubah `CREATE_USER_FUNCTION` di `index.html`), dengan **Verify JWT dimatikan** (fungsi memverifikasi sesi dan peran owner sendiri). Kunci admin otomatis tersedia di Edge Function sebagai `SUPABASE_SERVICE_ROLE_KEY`; jangan pernah menaruhnya di frontend.

Akun baru langsung aktif dengan kata sandi sementara dari owner. Setiap pengguna dapat mengganti kata sandinya lewat **⋮ → Ganti kata sandi**. Owner tidak dapat mengubah peran akunnya sendiri, dan database menolak perubahan yang membuat tidak ada owner sama sekali.

## Vercel

Gunakan framework preset **Vite**, build command `npm run build`, dan output directory `dist`. Tambahkan `VITE_SUPABASE_URL` serta `VITE_SUPABASE_PUBLISHABLE_KEY` sebagai environment variables di Vercel. Jangan menambahkan key secret/service-role.
