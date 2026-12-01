'use client';

import { useEffect, useState } from 'react';
import Link from 'next/link';
import { useRouter } from 'next/navigation';
import { useAuth } from '../../contexts/AuthContext';
import CellLogo from '../../components/CellLogo';

function b64url(bytes: Uint8Array): string {
  let s = '';
  bytes.forEach((b) => { s += String.fromCharCode(b); });
  return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

async function startGoogleFlow() {
  const verifier = b64url(crypto.getRandomValues(new Uint8Array(48)));
  const challenge = b64url(new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(verifier))));
  const state = b64url(crypto.getRandomValues(new Uint8Array(24)));
  sessionStorage.setItem('google_pkce_verifier', verifier);
  sessionStorage.setItem('google_oauth_state', state);
  const redirectUri = `${window.location.origin}/auth/google-callback`;
  const params = new URLSearchParams({
    provider: 'google',
    redirect_uri: redirectUri,
    state,
    code_challenge: challenge,
    code_challenge_method: 'S256',
  });
  // Through the same-origin proxy so the 302 to Google lands in the browser.
  window.location.href = `/api/proxy/v1/auth/authorize?${params.toString()}`;
}

export default function AuthPage() {
  const [isSubmitting, setIsSubmitting] = useState(false);
  const [notice, setNotice] = useState('');
  const router = useRouter();
  const { error, isAuthenticated } = useAuth();
  useEffect(() => {
    if (isAuthenticated) router.replace('/home');
    else if (new URLSearchParams(window.location.search).get('verified') === '1') setNotice('Email verified. Sign in to continue.');
  }, [isAuthenticated, router]);
  const submit = (e: React.FormEvent) => {
    e.preventDefault();
    setIsSubmitting(true);
    startGoogleFlow().catch(() => setIsSubmitting(false));
  };
  return <main className="auth-page">
    <header><Link href="/" className="portal-brand"><span className="cell"><CellLogo size={30} tone="light" /></span><strong>thothHUB</strong></Link><small>Device cloud</small></header>
    <section><p className="editorial-label">PRIVATE WORKSPACE</p><h1>Welcome<br/>back.</h1><p className="auth-intro">One Google account for thothHUB, your devices, captures, and research tools.</p></section>
    <form onSubmit={submit}>
      <h2>Sign in</h2>{error && <p className="auth-error">{typeof error === 'string' ? error : 'Unable to continue'}</p>}{notice && <p className="auth-notice">{notice}</p>}
      <div className="auth-actions"><button className="auth-primary" disabled={isSubmitting}>{isSubmitting ? 'Redirecting to Google…' : 'Continue with Google'}</button></div>
      <p className="auth-help">New accounts are created on first sign-in. Independent username/password accounts were retired.</p>
    </form>
  </main>;
}
