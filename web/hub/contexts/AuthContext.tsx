'use client';

import { createContext, useContext, useState, useEffect, ReactNode } from 'react';
import { useRouter } from 'next/navigation';

type User = {
  username: string;
  token: string;
  role?: number;  // 0=user, 1=admin
  plan?: string;
  userId?: number;
} | null;

type Entitlements = Record<string, any> | null;

type AuthContextType = {
  user: User;
  entitlements: Entitlements;
  /** Google-only sign-in: exchange the broker auth code for the Brain
   * session (HttpOnly cookie) + bearer token. */
  loginWithGoogle: (code: string, codeVerifier: string) => Promise<boolean>;
  logout: () => void;
  isAuthenticated: boolean;
  isLoading: boolean;
  error: string | null;
};

const AuthContext = createContext<AuthContextType | undefined>(undefined);

function decodeTokenPayload(token: string): Record<string, any> | null {
  try {
    const encoded = token.split('.')[1];
    if (!encoded) return null;
    const normalized = encoded.replace(/-/g, '+').replace(/_/g, '/').padEnd(Math.ceil(encoded.length / 4) * 4, '=');
    return JSON.parse(atob(normalized));
  } catch {
    return null;
  }
}

function tokenIsExpired(token: string): boolean {
  const expires = Number(decodeTokenPayload(token)?.exp);
  return Number.isFinite(expires) && expires * 1000 <= Date.now();
}

async function fetchProfile(token?: string): Promise<Response> {
  const controller = new AbortController();
  const timeout = window.setTimeout(() => controller.abort(), 10000);
  try {
    return await fetch('/api/proxy/profile', {
      headers: {
        ...(token ? { Authorization: `Bearer ${token}` } : {}),
        Accept: 'application/json',
      },
      cache: 'no-store',
      signal: controller.signal,
    });
  } finally {
    window.clearTimeout(timeout);
  }
}

// "Remember this device" unchecked → credentials live in sessionStorage and
// die with the browser tab; checked → localStorage across restarts.
// auth_persist records which store the active session uses.
function authStore(): Storage {
  try {
    return localStorage.getItem('auth_persist') === '0' ? sessionStorage : localStorage;
  } catch {
    return localStorage;
  }
}

function clearStoredAuth() {
  try {
    localStorage.removeItem('auth_token');
    localStorage.removeItem('user');
    sessionStorage.removeItem('auth_token');
    sessionStorage.removeItem('user');
  } catch { /* storage unavailable */ }
}

export function AuthProvider({ children }: { children: ReactNode }) {
  const [user, setUser] = useState<User>(null);
  const [entitlements, setEntitlements] = useState<Entitlements>(null);
  const [isLoading, setIsLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const router = useRouter();

  // Fetch the plan entitlement set — drives gated UI (downloads, etc.).
  const refreshEntitlements = async () => {
    try {
      const res = await fetch('/api/proxy/account/entitlements', {
        headers: { Accept: 'application/json' },
        cache: 'no-store',
      });
      if (res.ok) {
        const data = await res.json();
        setEntitlements(data.entitlements || null);
        if (data.plan) {
          setUser((u) => (u ? { ...u, plan: data.plan } : u));
        }
      }
    } catch {
      /* entitlements are best-effort; pages degrade gracefully */
    }
  };

  // Restore only a token whose account still exists. Long-lived JWTs from a
  // removed account must not trap the browser inside a broken protected shell.
  useEffect(() => {
    let active = true;
    const clearAuth = () => {
      clearStoredAuth();
      if (active) setUser(null);
    };
    const restore = async () => {
      const store = authStore();
      const token = store.getItem('auth_token');
      const userStr = store.getItem('user');
      if (!token || tokenIsExpired(token)) {
        // Fall through to the cookie path — with remember=0 the cookie is
        // session-scoped, so it still dies with the browser while allowing
        // other tabs in the same session to restore.
        clearStoredAuth();
      } else {
        try {
          const response = await fetchProfile(token);
          if (!response.ok) throw new Error(`Stored session rejected (${response.status})`);
          const profile = await response.json();
          const stored = userStr ? JSON.parse(userStr) : {};
          const restored = {
            ...stored,
            username: profile.username || stored.username,
            role: profile.role ?? stored.role ?? 0,
            plan: profile.plan ?? stored.plan,
            userId: profile.userId ?? profile.user_id ?? stored.userId,
            token,
          };
          store.setItem('user', JSON.stringify(restored));
          if (active) setUser(restored);
          refreshEntitlements();
          return;
        } catch {
          // Stored bearer token failed — fall back to the HttpOnly
          // session cookie (the proxy forwards it to Brain).
        }
      }
      try {
        const response = await fetchProfile();
        if (!response.ok) throw new Error('No valid session');
        const profile = await response.json();
        const restored = {
          username: profile.username,
          role: profile.role ?? 0,
          plan: profile.plan,
          userId: profile.userId ?? profile.user_id,
          token: '',  // cookie session — no bearer token needed
        };
        authStore().setItem('user', JSON.stringify(restored));
        if (active) setUser(restored);
        refreshEntitlements();
      } catch {
        clearAuth();
      }
    };
    restore().finally(() => { if (active) setIsLoading(false); });
    return () => { active = false; };
  }, []);

  const loginWithGoogle = async (code: string, codeVerifier: string): Promise<boolean> => {
    setError(null);
    try {
      const controller = new AbortController();
      const timeoutId = setTimeout(() => controller.abort(), 45000);
      const response = await fetch('/api/proxy/v1/auth/google', {
        method: 'POST',
        headers: {
          'Content-Type': 'application/x-www-form-urlencoded',
          'Accept': 'application/json',
        },
        body: new URLSearchParams({ code, code_verifier: codeVerifier }).toString(),
        signal: controller.signal,
      });
      clearTimeout(timeoutId);

      const data = await response.json().catch(() => ({}));
      if (!response.ok || !data.access_token) {
        setError(
          typeof data.detail === 'string'
            ? data.detail
            : 'Google sign-in failed. Please try again.');
        return false;
      }

      const userData = {
        username: data.username || '',
        token: data.access_token,
        role: data.role ?? 0,
        plan: data.plan || null,
        userId: data.user_id,
      };

      localStorage.setItem('auth_persist', '1');
      const store = authStore();
      clearStoredAuth();
      store.setItem('auth_token', data.access_token);
      store.setItem('user', JSON.stringify(userData));

      setUser(userData);
      refreshEntitlements();
      return true;
    } catch (err: any) {
      console.error('Google sign-in error:', err);
      setError(err?.name === 'AbortError'
        ? 'Sign-in request timed out. Please try again.'
        : 'An unexpected error occurred. Please try again.');
      return false;
    }
  };

  const logout = () => {
    navigator.serviceWorker?.ready.then((registration) => registration.active?.postMessage('CLEAR_PRIVATE_CACHE')).catch(() => undefined);
    // Clear the HttpOnly session cookie server-side (best-effort).
    fetch('/api/proxy/logout', { method: 'POST', cache: 'no-store' }).catch(() => undefined);
    clearStoredAuth();
    localStorage.removeItem('auth_persist');
    setUser(null);
    setEntitlements(null);
    router.replace('/auth');
  };

  return (
    <AuthContext.Provider
      value={{
        user,
        entitlements,
        loginWithGoogle,
        logout,
        isAuthenticated: !!user,
        isLoading,
        error,
      }}
    >
      {children}
    </AuthContext.Provider>
  );
};

export const useAuth = (): AuthContextType => {
  const context = useContext(AuthContext);
  if (context === undefined) {
    throw new Error('useAuth must be used within an AuthProvider');
  }
  return context;
};

// Protected route component
export const ProtectedRoute = ({ children }: { children: ReactNode }) => {
  const { isAuthenticated, isLoading } = useAuth();
  const router = useRouter();

  useEffect(() => {
    if (!isLoading && !isAuthenticated) {
      router.push('/auth');
    }
  }, [isAuthenticated, isLoading, router]);

  if (isLoading) {
    return <div>Loading...</div>;
  }

  if (!isAuthenticated) {
    return null;
  }

  return <>{children}</>;
};
