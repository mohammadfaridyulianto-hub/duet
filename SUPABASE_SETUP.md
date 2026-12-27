# Panduan Mengaktifkan Login, Cloud Database & Kode Lisensi **Duet** (Gratis — 2 Menit)

Duet sudah dilengkapi sistem **Login (Email/Password & Google Opsional) + Cloud Database (Supabase) + Sistem Kode Aktivasi / Lisensi + Panel Penjual (Admin)** yang 100% aman dengan PostgreSQL **Row Level Security (RLS)**.

> **Saat `assets/config.js` belum diisi:** Duet tetap berjalan normal dalam **Mode Lokal** supaya Anda bisa test tampilan & fitur terlebih dahulu.
> **Begitu `supabaseUrl` & `supabaseAnonKey` diisi:** Sistem Login, Aktivasi Lisensi, Sinkronisasi Otomatis HP ↔ PC, dan Panel Penjual otomatis aktif untuk semua pengunjung!

---

## Langkah 1 — Buat Project Gratis di Supabase (1 Menit)
1. Buka **https://supabase.com** → daftar/login gratis → klik **New Project**.
2. Isi:
   - **Name**: `duet-app`
   - **Database Password**: buat password kuat (simpan di catatan)
   - **Region**: pilih **`Southeast Asia (Singapore)`** agar akses di Indonesia paling cepat.
3. Klik **Create new project** (tunggu ±1 menit sampai siap).

## Langkah 2 — Jalankan Database Schema (30 Detik)
1. Di sidebar kiri dashboard Supabase, klik **SQL Editor → New query**.
2. Buka file [`supabase/schema.sql`](./supabase/schema.sql), salin **semua isinya**, tempel ke SQL Editor Supabase, lalu klik **Run**.
3. Pastikan muncul pesan **`Success. No rows returned`**.

## Langkah 3 — Atur Login Email Instan (Tanpa Ribet Verifikasi) *(Opsional tapi Disarankan)*
Agar pembeli baru bisa langsung daftar → masukkan kode lisensi → pakai tanpa menunggu email verifikasi:
1. Di Supabase, buka **Authentication → Providers → Email**.
2. Matikan opsi **Confirm email** *(opsional — jika tetap dinyalakan, user harus klik link verifikasi di email mereka terlebih dahulu)*.
3. Klik **Save**.

> *(Opsional)* Jika ingin mengaktifkan **Masuk dengan Google**, aktifkan di **Authentication → Providers → Google**, lalu ubah `enableGoogleLogin: true` di `assets/config.js`.

## Langkah 4 — Hubungkan Duet ke Supabase (30 Detik)
1. Di Supabase, buka **Project Settings → API** (ikon gerigi kiri bawah).
2. Salin:
   - **Project URL** (contoh: `https://xxxxxx.supabase.co`)
   - **anon public key** *(JANGAN pakai `service_role`!)*
3. Tempelkan ke file [`assets/config.js`](./assets/config.js):
   ```js
   window.DUET_CLOUD_CONFIG = {
     supabaseUrl: 'https://xxxxxx.supabase.co',
     supabaseAnonKey: 'eyJhbGciOiJIUzI1NiIs...',
     appName: 'Duet',
     buyUrl: 'https://lynk.id/namamu/duet', // opsional link halaman beli
     supportWa: '6281234567890',            // opsional nomor WA admin
     enableGoogleLogin: false
   };
   ```
4. Push perubahan ke GitHub (`gh-pages`) → Vercel otomatis meng-update **`https://duet-id.vercel.app`** dalam ±20 detik!

## Langkah 5 — Jadikan Akun Anda Sebagai Admin / Penjual
1. Buka aplikasi Duet (`https://duet-id.vercel.app`), klik **Daftar Akun**, daftar menggunakan email Anda sendiri.
2. Kembali ke **Supabase → SQL Editor**, jalankan 1 baris ini (ganti dengan email Anda):
   ```sql
   UPDATE public.profiles
   SET is_admin = true, plan_type = 'lifetime', activated_at = now()
   WHERE email = 'EMAIL_ANDA@gmail.com';
   ```
3. Refresh aplikasi Duet → di sidebar kiri akan otomatis muncul menu **👑 Panel Penjual**!
4. Dari situ Anda bisa:
   - Melihat total pengguna terdaftar & pembeli aktif.
   - **Generate Kode Lisensi** (`Lifetime`, `1 Bulan`, `1 Tahun`, `Trial 7 Hari`).
   - Klik **Salin Pesan WA** untuk langsung mengirim instruksi aktivasi ke pembeli di WhatsApp / Lynk.id / Mayar.
   - **Cabut Kode** jika terjadi *refund* atau penyalahgunaan.
