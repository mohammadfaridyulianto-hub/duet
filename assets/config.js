/**
 * ============================================================================
 * KONFIGURASI CLOUD SUPABASE & PENJUALAN — DUET
 * ============================================================================
 * Cara isi (hanya 1 menit):
 * 1. Buka https://supabase.com -> Buat project gratis -> jalankan supabase/schema.sql
 * 2. Buka Project Settings -> API
 * 3. Salin "Project URL" ke supabaseUrl dan "anon public" key ke supabaseAnonKey
 *    (AMAN ditaruh di frontend karena keamanan data dilindungi oleh RLS PostgreSQL!)
 *    JANGAN PERNAH menaruh "service_role" key di file ini!
 *
 * Jika kedua kolom ini masih kosong (''), Duet otomatis berjalan dalam Mode Lokal
 * agar tetap bisa diuji coba sebelum server Supabase disambungkan.
 */
window.DUET_CLOUD_CONFIG = {
  supabaseUrl: 'https://tihziqrxanskppnxlbzx.supabase.co',
  supabaseAnonKey: 'sb_publishable_OeHM8uUJKHnMkgD2UP0lzQ_wTiDyRld',

  // Opsional: Tombol di layar aktivasi lisensi untuk pembeli baru
  appName: 'Duet',
  buyUrl: '',      // contoh: 'https://lynk.id/namamu/duet' atau 'https://mayar.to/...'
  supportWa: '',   // contoh: '6281234567890' (tanpa + atau spasi)
  enableGoogleLogin: false // ubah ke true setelah mengaktifkan Google Provider di Supabase Auth
};
