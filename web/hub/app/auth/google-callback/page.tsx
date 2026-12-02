'use client';

import { useEffect, useRef, useState } from 'react';
import Link from 'next/link';
import { useRouter } from 'next/navigation';
import { useAuth } from '../../../contexts/AuthContext';
import CellLogo from '../../../components/CellLogo';

export default function GoogleCallbackPage() {
  const [status, setStatus] = useState('Completing sign-in…');
  const [failed, setFailed] = useState(false);
  const router = useRouter();
  const { loginWithGoogle } = useAuth();
  const ran = useRef(false);

  useEffect(() => {
    if (ran.current) return;
    ran.current = true;
    const params = new URLSearchParams(window.location.search);
    const error = params.get('error');
    const code = params.get('code');
    const state = params.get('state');
    const finish = async () => {
      if (error) throw new Error(decodeURIComponent(error));
      const verifier = sessionStorage.getItem('google_pkce_verifier');
      const expectedState = sessionStorage.getItem('google_oauth_state');
      sessionStorage.removeItem('google_pkce_verifier');
      sessionStorage.removeItem('google_oauth_state');
      if (!code || !state || state !== expectedState) throw new Error('Sign-in state mismatch. Please retry.');
      if (!verifier) throw new Error('Sign-in session expired. Please retry.');
      if (await loginWithGoogle(code, verifier)) router.replace('/home');
      else throw new Error('Google sign-in was rejected. Please retry.');
    };
    finish().catch((err) => {
      setStatus(err?.message || 'Sign-in failed.');
      setFailed(true);
    });
  }, [loginWithGoogle, router]);

  return <main className="auth-page">
    <header><Link href="/" className="portal-brand"><span className="cell"><CellLogo size={30} tone="light" /></span><strong>thothHUB</strong></Link><small>Device cloud</small></header>
    <section><p className="editorial-label">PRIVATE WORKSPACE</p><h1>{failed ? 'Sign-in\nfailed.' : 'Signing\nin.'}</h1>
      <p className="auth-intro">{status}</p>
      {failed && <p className="auth-intro"><Link href="/auth">Back to sign-in</Link></p>}
    </section>
  </main>;
}
