/* ==========================================================================
   DUET — CLOUD AUTH, LICENSE GATE, REAL-TIME SYNC & SELLER ADMIN MODULE
   Powered by Supabase (PostgreSQL + Auth + Row Level Security)
   ========================================================================== */

let sbClient = null;
let currentSession = null;
let currentProfile = null;
let cloudLastSyncedAt = null;
let pushTimer = null;
let cloudPushInFlight = false;
let cloudPendingPush = null;

function getCloudConfig() {
  const cfg = (typeof window !== 'undefined' && window.DUET_CLOUD_CONFIG) || {};
  return {
    supabaseUrl: String(cfg.supabaseUrl || '').trim(),
    supabaseAnonKey: String(cfg.supabaseAnonKey || '').trim(),
    appName: String(cfg.appName || 'Duet').trim(),
    buyUrl: String(cfg.buyUrl || '').trim(),
    supportWa: String(cfg.supportWa || '').replace(/[^0-9]/g, ''),
    enableGoogleLogin: Boolean(cfg.enableGoogleLogin)
  };
}

export function isCloudConfigured() {
  const cfg = getCloudConfig();
  return Boolean(cfg.supabaseUrl && cfg.supabaseAnonKey && /^https:\/\//i.test(cfg.supabaseUrl));
}

export function getStoreMeta() {
  return getCloudConfig();
}

export function getSession() {
  return currentSession;
}

export function getProfile() {
  return currentProfile;
}

export function getLastSyncedAt() {
  return cloudLastSyncedAt;
}

export function isLicenseActive(profile = currentProfile) {
  if (!profile) return false;
  if (profile.is_admin) return true;
  if (!profile.plan_type || profile.plan_type === 'none') return false;
  if (profile.plan_type === 'lifetime') return true;
  if (!profile.license_expires_at) return true;
  return new Date(profile.license_expires_at).getTime() > Date.now();
}

export function getPlanLabel(profile = currentProfile) {
  if (!profile) return 'Belum Aktif';
  if (profile.is_admin) return 'Admin / Penjual';
  const map = {
    lifetime: 'Lifetime (Selamanya)',
    yearly: 'Tahunan',
    monthly: 'Bulanan',
    trial: 'Trial',
    none: 'Belum Aktif'
  };
  const base = map[profile.plan_type] || profile.plan_type;
  if (profile.plan_type !== 'lifetime' && profile.plan_type !== 'none' && profile.license_expires_at) {
    const exp = new Date(profile.license_expires_at).toLocaleDateString('id-ID', {
      day: '2-digit',
      month: 'short',
      year: 'numeric'
    });
    return `${base} (s/d ${exp})`;
  }
  return base;
}

function getClient() {
  if (sbClient) return sbClient;
  if (!isCloudConfigured()) return null;
  if (typeof window === 'undefined' || !window.supabase || typeof window.supabase.createClient !== 'function') {
    return null;
  }
  const cfg = getCloudConfig();
  sbClient = window.supabase.createClient(cfg.supabaseUrl, cfg.supabaseAnonKey, {
    auth: {
      persistSession: true,
      autoRefreshToken: true,
      detectSessionInUrl: true
    }
  });
  return sbClient;
}

export async function initCloudSession({ onAuthChange } = {}) {
  const client = getClient();
  if (!client) {
    return { configured: false, session: null, profile: null };
  }

  try {
    const { data, error } = await client.auth.getSession();
    if (!error && data?.session) {
      currentSession = data.session;
      currentProfile = await fetchProfile();
    } else {
      currentSession = null;
      currentProfile = null;
    }
  } catch (_) {
    currentSession = null;
    currentProfile = null;
  }

  if (typeof onAuthChange === 'function') {
    client.auth.onAuthStateChange(async (event, session) => {
      const prevUid = currentSession?.user?.id || null;
      const nextUid = session?.user?.id || null;
      currentSession = session || null;

      if (event === 'SIGNED_OUT' || !nextUid) {
        currentProfile = null;
        cloudLastSyncedAt = null;
        onAuthChange({ event, session: null, profile: null });
        return;
      }

      if (event === 'SIGNED_IN' || event === 'TOKEN_REFRESHED' || event === 'USER_UPDATED' || prevUid !== nextUid) {
        currentProfile = await fetchProfile();
        onAuthChange({ event, session: currentSession, profile: currentProfile });
      }
    });
  }

  return {
    configured: true,
    session: currentSession,
    profile: currentProfile
  };
}

export async function fetchProfile() {
  const client = getClient();
  if (!client || !currentSession?.user?.id) return null;

  const { data, error } = await client
    .from('profiles')
    .select('id, email, full_name, monthly_budget, is_admin, plan_type, license_key, license_expires_at, activated_at, updated_at')
    .eq('id', currentSession.user.id)
    .maybeSingle();

  if (error) {
    console.warn('fetchProfile error:', error.message);
    return currentProfile;
  }

  // Fallback create profile row if trigger was missed
  if (!data) {
    const payload = {
      id: currentSession.user.id,
      email: currentSession.user.email || '',
      full_name: currentSession.user.user_metadata?.full_name || ''
    };
    const ins = await client.from('profiles').insert(payload).select().maybeSingle();
    if (ins.data) {
      currentProfile = ins.data;
      return currentProfile;
    }
  }

  currentProfile = data || null;
  return currentProfile;
}

export async function signUpWithEmail(email, password, fullName = '') {
  const client = getClient();
  if (!client) return { ok: false, error: 'Layanan cloud belum dikonfigurasi.' };

  const { data, error } = await client.auth.signUp({
    email: String(email || '').trim().toLowerCase(),
    password: String(password || ''),
    options: {
      data: { full_name: String(fullName || '').trim() }
    }
  });

  if (error) {
    return { ok: false, error: translateAuthError(error.message) };
  }

  // In Supabase, if email confirmation is enabled, session may be null until verified
  const needsEmailConfirm = Boolean(data?.user && !data?.session);
  if (data?.session) {
    currentSession = data.session;
    currentProfile = await fetchProfile();
  }
  return { ok: true, needsEmailConfirm, session: data?.session || null, profile: currentProfile };
}

export async function signInWithEmail(email, password) {
  const client = getClient();
  if (!client) return { ok: false, error: 'Layanan cloud belum dikonfigurasi.' };

  const { data, error } = await client.auth.signInWithPassword({
    email: String(email || '').trim().toLowerCase(),
    password: String(password || '')
  });

  if (error) {
    return { ok: false, error: translateAuthError(error.message) };
  }

  currentSession = data.session;
  currentProfile = await fetchProfile();
  return { ok: true, session: currentSession, profile: currentProfile };
}

export async function signInWithGoogle() {
  const client = getClient();
  if (!client) return { ok: false, error: 'Layanan cloud belum dikonfigurasi.' };

  const { error } = await client.auth.signInWithOAuth({
    provider: 'google',
    options: {
      redirectTo: window.location.origin + window.location.pathname
    }
  });
  if (error) return { ok: false, error: translateAuthError(error.message) };
  return { ok: true };
}

export async function sendPasswordReset(email) {
  const client = getClient();
  if (!client) return { ok: false, error: 'Layanan cloud belum dikonfigurasi.' };

  const { error } = await client.auth.resetPasswordForEmail(String(email || '').trim().toLowerCase(), {
    redirectTo: window.location.origin + window.location.pathname
  });
  if (error) return { ok: false, error: translateAuthError(error.message) };
  return { ok: true };
}

export async function signOutCloud() {
  const client = getClient();
  if (client) {
    await client.auth.signOut().catch(() => {});
  }
  currentSession = null;
  currentProfile = null;
  cloudLastSyncedAt = null;
}

export async function redeemLicenseCode(code) {
  const client = getClient();
  if (!client || !currentSession) {
    return { ok: false, error: 'Silakan login terlebih dahulu.' };
  }

  const { data, error } = await client.rpc('redeem_license', {
    p_code: String(code || '').trim().toUpperCase()
  });

  if (error) {
    return { ok: false, error: error.message || 'Gagal memverifikasi kode lisensi.' };
  }
  if (!data || !data.ok) {
    return { ok: false, error: data?.error || 'Kode lisensi tidak valid.' };
  }

  currentProfile = await fetchProfile();
  return { ok: true, data, profile: currentProfile };
}

export async function pullCloudAppData() {
  const client = getClient();
  if (!client || !currentSession?.user?.id) {
    return { ok: false, error: 'Belum login.' };
  }

  const { data, error } = await client
    .from('user_app_data')
    .select('transactions, installments, goals, routines, settings, updated_at')
    .eq('user_id', currentSession.user.id)
    .maybeSingle();

  if (error) {
    return { ok: false, error: error.message || 'Gagal menarik data dari cloud.' };
  }

  if (!data) {
    return { ok: true, exists: false, data: null };
  }

  cloudLastSyncedAt = data.updated_at || new Date().toISOString();
  return { ok: true, exists: true, data };
}

export async function pushCloudAppDataImmediate(state, settings = {}) {
  const client = getClient();
  if (!client || !currentSession?.user?.id) {
    return { ok: false, error: 'Belum login.' };
  }
  if (!isLicenseActive()) {
    return { ok: false, error: 'Lisensi belum aktif.' };
  }
  if (cloudPushInFlight) {
    cloudPendingPush = { state, settings };
    return { ok: false, queued: true };
  }

  cloudPushInFlight = true;
  try {
    const nowIso = new Date().toISOString();
    const payload = {
      user_id: currentSession.user.id,
      transactions: Array.isArray(state.transactions) ? state.transactions : [],
      installments: Array.isArray(state.installments) ? state.installments : [],
      goals: Array.isArray(state.goals) ? state.goals : [],
      routines: Array.isArray(state.routines) ? state.routines : [],
      settings: {
        userName: settings.userName || '',
        monthlyBudget: Number(settings.monthlyBudget) || 0,
        privacyMask: Boolean(settings.privacyMask)
      },
      updated_at: nowIso
    };

    const { error } = await client
      .from('user_app_data')
      .upsert(payload, { onConflict: 'user_id' });

    if (error) throw error;

    // Mirror basic profile info too (safe columns)
    if (settings.userName !== undefined || settings.monthlyBudget !== undefined) {
      await client
        .from('profiles')
        .update({
          full_name: String(settings.userName || ''),
          monthly_budget: Number(settings.monthlyBudget) || 0
        })
        .eq('id', currentSession.user.id);
    }

    cloudLastSyncedAt = nowIso;
    return { ok: true, syncedAt: nowIso };
  } catch (err) {
    return { ok: false, error: err?.message || 'Gagal menyimpan ke cloud.' };
  } finally {
    cloudPushInFlight = false;
    if (cloudPendingPush) {
      const next = cloudPendingPush;
      cloudPendingPush = null;
      pushCloudAppDataImmediate(next.state, next.settings);
    }
  }
}

export function scheduleCloudPush(getStateFn, getSettingsFn, { onDone } = {}) {
  if (!isCloudConfigured() || !currentSession || !isLicenseActive()) return;
  if (pushTimer) clearTimeout(pushTimer);
  pushTimer = setTimeout(async () => {
    pushTimer = null;
    const res = await pushCloudAppDataImmediate(getStateFn(), getSettingsFn());
    if (typeof onDone === 'function') onDone(res);
  }, 650);
}

/* ==========================================================================
   SELLER ADMIN FUNCTIONS (ONLY WORKS WHEN profiles.is_admin === true)
   ========================================================================== */

export async function adminGetStats() {
  const client = getClient();
  if (!client || !currentProfile?.is_admin) return { ok: false, error: 'Khusus admin.' };
  const { data, error } = await client.rpc('admin_dashboard_stats');
  if (error) return { ok: false, error: error.message };
  return data || { ok: false };
}

export async function adminListLicenses() {
  const client = getClient();
  if (!client || !currentProfile?.is_admin) return { ok: false, error: 'Khusus admin.' };
  const { data, error } = await client.rpc('admin_list_licenses');
  if (error) return { ok: false, error: error.message };
  return data || { ok: false, licenses: [] };
}

export async function adminGenerateLicenses({ count = 1, plan = 'lifetime', durationDays = null, note = '' }) {
  const client = getClient();
  if (!client || !currentProfile?.is_admin) return { ok: false, error: 'Khusus admin.' };
  const { data, error } = await client.rpc('admin_generate_licenses', {
    p_count: Number(count) || 1,
    p_plan: String(plan || 'lifetime'),
    p_duration_days: durationDays ? Number(durationDays) : null,
    p_note: String(note || '')
  });
  if (error) return { ok: false, error: error.message };
  return data || { ok: false };
}

export async function adminRevokeLicense(code) {
  const client = getClient();
  if (!client || !currentProfile?.is_admin) return { ok: false, error: 'Khusus admin.' };
  const { data, error } = await client.rpc('admin_revoke_license', {
    p_code: String(code || '').trim().toUpperCase()
  });
  if (error) return { ok: false, error: error.message };
  return data || { ok: false };
}

function translateAuthError(msg) {
  const s = String(msg || '');
  if (/invalid login credentials/i.test(s)) return 'Email atau password salah.';
  if (/email not confirmed/i.test(s)) return 'Email belum dikonfirmasi. Cek kotak masuk / spam email kamu.';
  if (/user already registered/i.test(s)) return 'Email ini sudah terdaftar. Silakan masuk (Login).';
  if (/password should be at least/i.test(s)) return 'Password minimal 6 karakter.';
  if (/rate limit/i.test(s)) return 'Terlalu banyak percobaan. Tunggu beberapa saat lalu coba lagi.';
  return s || 'Terjadi kesalahan autentikasi.';
}
