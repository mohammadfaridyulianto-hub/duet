-- ============================================================================
-- DUET — SUPABASE CLOUD DATABASE, AUTH, RLS & LICENSE ACTIVATION SCHEMA
-- Jalankan seluruh script ini SEKALI di: Supabase Dashboard -> SQL Editor -> Run
-- Aman dijalankan ulang (idempotent).
-- ============================================================================

-- 1. TABEL PROFIL & STATUS LISENSI PENGGUNA
CREATE TABLE IF NOT EXISTS public.profiles (
  id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  email text,
  full_name text DEFAULT '',
  monthly_budget numeric DEFAULT 0,
  is_admin boolean NOT NULL DEFAULT false,
  plan_type text NOT NULL DEFAULT 'none' CHECK (plan_type IN ('none', 'trial', 'monthly', 'yearly', 'lifetime')),
  license_key text,
  license_expires_at timestamptz,
  activated_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- 2. TABEL DATA KEUANGAN PRIBADI PER PENGGUNA (100% TERISOLASI DENGAN RLS)
CREATE TABLE IF NOT EXISTS public.user_app_data (
  user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  transactions jsonb NOT NULL DEFAULT '[]'::jsonb,
  installments jsonb NOT NULL DEFAULT '[]'::jsonb,
  goals jsonb NOT NULL DEFAULT '[]'::jsonb,
  routines jsonb NOT NULL DEFAULT '[]'::jsonb,
  settings jsonb NOT NULL DEFAULT '{}'::jsonb,
  client_version integer NOT NULL DEFAULT 1,
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- 3. TABEL KODE LISENSI / AKTIVASI PENJUAL (HANYA ADMIN YANG BISA AKSES)
CREATE TABLE IF NOT EXISTS public.licenses (
  code text PRIMARY KEY,
  plan_type text NOT NULL DEFAULT 'lifetime' CHECK (plan_type IN ('trial', 'monthly', 'yearly', 'lifetime')),
  duration_days integer, -- NULL untuk lifetime
  note text DEFAULT '',
  status text NOT NULL DEFAULT 'unused' CHECK (status IN ('unused', 'redeemed', 'revoked')),
  redeemed_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  redeemed_email text,
  redeemed_at timestamptz,
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_licenses_status ON public.licenses(status);
CREATE INDEX IF NOT EXISTS idx_licenses_created_at ON public.licenses(created_at DESC);

-- ============================================================================
-- AKTIFKAN ROW LEVEL SECURITY (RLS)
-- ============================================================================
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.user_app_data ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.licenses ENABLE ROW LEVEL SECURITY;

-- Policy: profiles (pengguna hanya baca/edit profil sendiri)
DROP POLICY IF EXISTS "profiles_select_own" ON public.profiles;
CREATE POLICY "profiles_select_own"
  ON public.profiles FOR SELECT
  USING (auth.uid() = id);

DROP POLICY IF EXISTS "profiles_insert_own" ON public.profiles;
CREATE POLICY "profiles_insert_own"
  ON public.profiles FOR INSERT
  WITH CHECK (
    auth.uid() = id
    AND is_admin = false
    AND plan_type = 'none'
    AND license_key IS NULL
    AND license_expires_at IS NULL
    AND activated_at IS NULL
  );

DROP POLICY IF EXISTS "profiles_update_own" ON public.profiles;
CREATE POLICY "profiles_update_own"
  ON public.profiles FOR UPDATE
  USING (auth.uid() = id)
  WITH CHECK (auth.uid() = id);

-- Policy: user_app_data (pengguna HANYA bisa lihat & ubah data keuangannya sendiri)
DROP POLICY IF EXISTS "app_data_select_own" ON public.user_app_data;
CREATE POLICY "app_data_select_own"
  ON public.user_app_data FOR SELECT
  USING (auth.uid() = user_id);

DROP POLICY IF EXISTS "app_data_insert_own" ON public.user_app_data;
CREATE POLICY "app_data_insert_own"
  ON public.user_app_data FOR INSERT
  WITH CHECK (auth.uid() = user_id);

DROP POLICY IF EXISTS "app_data_update_own" ON public.user_app_data;
CREATE POLICY "app_data_update_own"
  ON public.user_app_data FOR UPDATE
  USING (auth.uid() = user_id)
  WITH CHECK (auth.uid() = user_id);

-- Policy: licenses (pengguna biasa TIDAK BISA membaca/mengubah daftar kode lisensi)
DROP POLICY IF EXISTS "licenses_admin_only" ON public.licenses;
CREATE POLICY "licenses_admin_only"
  ON public.licenses FOR ALL
  USING (
    EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = auth.uid() AND p.is_admin = true
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = auth.uid() AND p.is_admin = true
    )
  );

-- ============================================================================
-- TRIGGER KEAMANAN: CEGAH PENGGUNA MENGUBAH STATUS LISENSI / ADMIN SENDIRI
-- ============================================================================
CREATE OR REPLACE FUNCTION public.protect_profile_privileges()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF current_setting('app.bypass_profile_guard', true) = '1'
     OR current_user IN ('postgres', 'supabase_admin', 'service_role')
     OR auth.role() = 'service_role' THEN
    NEW.updated_at := now();
    RETURN NEW;
  END IF;

  -- Jika user biasa mencoba mengubah field sensitif dari browser, kembalikan ke nilai lama
  NEW.is_admin := OLD.is_admin;
  NEW.plan_type := OLD.plan_type;
  NEW.license_key := OLD.license_key;
  NEW.license_expires_at := OLD.license_expires_at;
  NEW.activated_at := OLD.activated_at;
  NEW.email := OLD.email;
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_protect_profile_privileges ON public.profiles;
CREATE TRIGGER trg_protect_profile_privileges
  BEFORE UPDATE ON public.profiles
  FOR EACH ROW
  EXECUTE FUNCTION public.protect_profile_privileges();

-- Trigger: otomatis buat baris profiles & user_app_data saat user baru mendaftar
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM set_config('app.bypass_profile_guard', '1', true);

  INSERT INTO public.profiles (id, email, full_name)
  VALUES (
    NEW.id,
    NEW.email,
    COALESCE(NEW.raw_user_meta_data->>'full_name', NEW.raw_user_meta_data->>'name', '')
  )
  ON CONFLICT (id) DO UPDATE
    SET email = EXCLUDED.email;

  INSERT INTO public.user_app_data (user_id)
  VALUES (NEW.id)
  ON CONFLICT (user_id) DO NOTHING;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW
  EXECUTE FUNCTION public.handle_new_user();

-- ============================================================================
-- HELPER INTERNAL: GENERATOR KODE LISENSI RAPI (DUET-XXXX-XXXX-XXXX)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.generate_duet_code_()
RETURNS text
LANGUAGE plpgsql
VOLATILE
AS $$
DECLARE
  chars constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  part text := '';
  result text := 'DUET';
  i int;
  j int;
  idx int;
BEGIN
  FOR i IN 1..3 LOOP
    part := '';
    FOR j IN 1..4 LOOP
      idx := 1 + floor(random() * length(chars))::int;
      part := part || substr(chars, idx, 1);
    END LOOP;
    result := result || '-' || part;
  END LOOP;
  RETURN result;
END;
$$;

-- ============================================================================
-- RPC: AKTIVASI / REDEEM KODE LISENSI OLEH PEMBELI
-- ============================================================================
CREATE OR REPLACE FUNCTION public.redeem_license(p_code text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_email text;
  v_clean_code text;
  v_lic public.licenses%ROWTYPE;
  v_expires timestamptz := NULL;
BEGIN
  IF v_uid IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Silakan login terlebih dahulu.');
  END IF;

  v_clean_code := upper(trim(COALESCE(p_code, '')));
  IF v_clean_code = '' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Masukkan kode lisensi terlebih dahulu.');
  END IF;

  SELECT * INTO v_lic
  FROM public.licenses
  WHERE code = v_clean_code
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Kode lisensi tidak ditemukan. Periksa kembali penulisan kodemu.');
  END IF;

  IF v_lic.status = 'revoked' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Kode lisensi ini telah dinonaktifkan oleh admin.');
  END IF;

  IF v_lic.status = 'redeemed' THEN
    IF v_lic.redeemed_by = v_uid THEN
      RETURN jsonb_build_object('ok', false, 'error', 'Kode lisensi ini sudah aktif di akunmu.');
    END IF;
    RETURN jsonb_build_object('ok', false, 'error', 'Kode lisensi ini sudah pernah digunakan oleh akun lain.');
  END IF;

  SELECT email INTO v_email FROM auth.users WHERE id = v_uid;

  IF v_lic.plan_type <> 'lifetime' AND v_lic.duration_days IS NOT NULL AND v_lic.duration_days > 0 THEN
    v_expires := now() + make_interval(days => v_lic.duration_days);
  END IF;

  UPDATE public.licenses
  SET status = 'redeemed',
      redeemed_by = v_uid,
      redeemed_email = COALESCE(v_email, ''),
      redeemed_at = now()
  WHERE code = v_clean_code;

  PERFORM set_config('app.bypass_profile_guard', '1', true);

  INSERT INTO public.profiles (id, email, plan_type, license_key, license_expires_at, activated_at)
  VALUES (v_uid, v_email, v_lic.plan_type, v_clean_code, v_expires, now())
  ON CONFLICT (id) DO UPDATE
    SET plan_type = EXCLUDED.plan_type,
        license_key = EXCLUDED.license_key,
        license_expires_at = EXCLUDED.license_expires_at,
        activated_at = EXCLUDED.activated_at,
        updated_at = now();

  INSERT INTO public.user_app_data (user_id)
  VALUES (v_uid)
  ON CONFLICT (user_id) DO NOTHING;

  RETURN jsonb_build_object(
    'ok', true,
    'plan_type', v_lic.plan_type,
    'license_key', v_clean_code,
    'expires_at', v_expires,
    'message', 'Lisensi berhasil diaktifkan!'
  );
END;
$$;

REVOKE ALL ON FUNCTION public.redeem_license(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.redeem_license(text) TO authenticated;

-- ============================================================================
-- RPC ADMIN (PENJUAL): BUAT, LIHAT & CABUT KODE LISENSI + STATISTIK
-- ============================================================================
CREATE OR REPLACE FUNCTION public.is_caller_admin_()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(
    (SELECT is_admin FROM public.profiles WHERE id = auth.uid()),
    false
  );
$$;

CREATE OR REPLACE FUNCTION public.admin_generate_licenses(
  p_count integer DEFAULT 1,
  p_plan text DEFAULT 'lifetime',
  p_duration_days integer DEFAULT NULL,
  p_note text DEFAULT ''
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_count int;
  v_plan text;
  v_days int;
  v_code text;
  v_codes jsonb := '[]'::jsonb;
  i int;
BEGIN
  IF NOT public.is_caller_admin_() THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Akses ditolak: khusus admin/penjual.');
  END IF;

  v_count := GREATEST(1, LEAST(50, COALESCE(p_count, 1)));
  v_plan := lower(COALESCE(p_plan, 'lifetime'));
  IF v_plan NOT IN ('trial', 'monthly', 'yearly', 'lifetime') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Tipe paket tidak valid.');
  END IF;

  IF v_plan = 'lifetime' THEN
    v_days := NULL;
  ELSIF p_duration_days IS NOT NULL AND p_duration_days > 0 THEN
    v_days := p_duration_days;
  ELSIF v_plan = 'trial' THEN
    v_days := 7;
  ELSIF v_plan = 'monthly' THEN
    v_days := 30;
  ELSE
    v_days := 365;
  END IF;

  FOR i IN 1..v_count LOOP
    LOOP
      v_code := public.generate_duet_code_();
      BEGIN
        INSERT INTO public.licenses (code, plan_type, duration_days, note, status, created_by)
        VALUES (v_code, v_plan, v_days, COALESCE(p_note, ''), 'unused', auth.uid());
        EXIT;
      EXCEPTION WHEN unique_violation THEN
        -- regenerate if collision
      END;
    END LOOP;
    v_codes := v_codes || jsonb_build_array(v_code);
  END LOOP;

  RETURN jsonb_build_object(
    'ok', true,
    'plan_type', v_plan,
    'duration_days', v_days,
    'codes', v_codes
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_list_licenses()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_rows jsonb;
BEGIN
  IF NOT public.is_caller_admin_() THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Akses ditolak: khusus admin/penjual.');
  END IF;

  SELECT COALESCE(jsonb_agg(to_jsonb(t)), '[]'::jsonb)
  INTO v_rows
  FROM (
    SELECT code, plan_type, duration_days, note, status, redeemed_email, redeemed_at, created_at
    FROM public.licenses
    ORDER BY created_at DESC
    LIMIT 200
  ) t;

  RETURN jsonb_build_object('ok', true, 'licenses', v_rows);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_revoke_license(p_code text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_clean text := upper(trim(COALESCE(p_code, '')));
  v_lic public.licenses%ROWTYPE;
BEGIN
  IF NOT public.is_caller_admin_() THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Akses ditolak: khusus admin/penjual.');
  END IF;

  SELECT * INTO v_lic FROM public.licenses WHERE code = v_clean FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Kode tidak ditemukan.');
  END IF;

  UPDATE public.licenses SET status = 'revoked' WHERE code = v_clean;

  IF v_lic.redeemed_by IS NOT NULL THEN
    PERFORM set_config('app.bypass_profile_guard', '1', true);
    UPDATE public.profiles
    SET plan_type = 'none', license_expires_at = NULL, updated_at = now()
    WHERE id = v_lic.redeemed_by AND license_key = v_clean;
  END IF;

  RETURN jsonb_build_object('ok', true, 'code', v_clean);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_dashboard_stats()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_total_users int;
  v_active_paid int;
  v_unused_lic int;
  v_redeemed_lic int;
BEGIN
  IF NOT public.is_caller_admin_() THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Akses ditolak: khusus admin/penjual.');
  END IF;

  SELECT count(*) INTO v_total_users FROM public.profiles;
  SELECT count(*) INTO v_active_paid
    FROM public.profiles
    WHERE plan_type <> 'none'
      AND (license_expires_at IS NULL OR license_expires_at > now());
  SELECT count(*) INTO v_unused_lic FROM public.licenses WHERE status = 'unused';
  SELECT count(*) INTO v_redeemed_lic FROM public.licenses WHERE status = 'redeemed';

  RETURN jsonb_build_object(
    'ok', true,
    'stats', jsonb_build_object(
      'total_users', v_total_users,
      'active_paid', v_active_paid,
      'unused_licenses', v_unused_lic,
      'redeemed_licenses', v_redeemed_lic
    )
  );
END;
$$;

REVOKE ALL ON FUNCTION public.admin_generate_licenses(integer, text, integer, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_list_licenses() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_revoke_license(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_dashboard_stats() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_generate_licenses(integer, text, integer, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_list_licenses() TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_revoke_license(text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_dashboard_stats() TO authenticated;

-- ============================================================================
-- LANGKAH TERAKHIR (SETELAH ANDA DAFTAR AKUN DI APLIKASI DUET):
-- Jadikan akun email Anda sendiri sebagai Admin/Penjual dengan perintah:
--
--   UPDATE public.profiles SET is_admin = true, plan_type = 'lifetime', activated_at = now()
--   WHERE email = 'EMAIL_ANDA@gmail.com';
--
-- ============================================================================
