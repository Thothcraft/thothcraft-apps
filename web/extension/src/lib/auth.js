// Account session — shared Thothcraft sign-in (Google → Firebase).
//
// Flow (same contract the desktop uses, adapted to chrome.identity):
//   1. chrome.identity.launchWebAuthFlow → {cloud}/v1/auth/authorize
//      (redirect_uri = https://<ext-id>.chromiumapp.org/)
//   2. Google consent → cloud callback → redirects to chromiumapp.org?code=…
//   3. POST {cloud}/v1/auth/token (code + PKCE verifier) → Google id_token
//   4. Firebase accounts:signInWithIdp → Firebase idToken + refreshToken
//   5. Firebase idToken is the Bearer for Cloud AND Edge Brains — one
//      account, one token, verified by firebase_auth on either profile.

import { pkcePair, randomToken } from "./pkce.js";
import { signInWithGoogleIdToken, refreshIdToken } from "./firebase.js";
import { createCloudClient } from "./cloud.js";

const ACCOUNT_KEY = "account";
const REFRESH_MARGIN_MS = 5 * 60 * 1000;

let cached = null;

async function loadAccount() {
  if (cached) return cached;
  const { [ACCOUNT_KEY]: account } = await chrome.storage.local.get(ACCOUNT_KEY);
  cached = account || null;
  return cached;
}

async function saveAccount(account) {
  cached = account;
  if (account) await chrome.storage.local.set({ [ACCOUNT_KEY]: account });
  else await chrome.storage.local.remove(ACCOUNT_KEY);
}

export function redirectUri() {
  return chrome.identity.getRedirectURL();
}

export async function getAccount() {
  return loadAccount();
}

export async function isSignedIn() {
  const account = await loadAccount();
  return Boolean(account?.refreshToken);
}

/**
 * Interactive Google sign-in via launchWebAuthFlow against the Cloud Brain
 * broker. Returns the stored account on success.
 */
export async function signIn(cloudEndpoint) {
  const cloud = createCloudClient(cloudEndpoint);
  const redirect = redirectUri();
  const state = randomToken(16);
  const { verifier, challenge } = await pkcePair();

  const authUrl = cloud.authorizeUrl({
    redirectUri: redirect,
    state,
    codeChallenge: challenge,
  });

  const finalUrl = await chrome.identity.launchWebAuthFlow({
    url: authUrl,
    interactive: true,
  });
  if (!finalUrl) throw new Error("Sign-in was cancelled");

  const landed = new URL(finalUrl);
  const code = landed.searchParams.get("code");
  const returnedState = landed.searchParams.get("state");
  if (!code) {
    const err = landed.searchParams.get("error");
    throw new Error(err ? `Sign-in failed: ${err}` : "Sign-in returned no code");
  }
  if (returnedState && returnedState !== state) {
    throw new Error("Sign-in state mismatch — aborting");
  }

  const exchanged = await cloud.exchangeCode({
    code,
    redirectUri: redirect,
    codeVerifier: verifier,
  });
  const googleIdToken = exchanged.id_token || exchanged.idToken;
  if (!googleIdToken) throw new Error("Token exchange returned no id_token");

  const fb = await signInWithGoogleIdToken(googleIdToken, redirect);
  const account = {
    uid: fb.uid,
    email: fb.email,
    displayName: fb.displayName,
    photoUrl: fb.photoUrl,
    idToken: fb.idToken,
    refreshToken: fb.refreshToken,
    idTokenExpiresAt: Date.now() + fb.expiresIn * 1000,
    signedInAt: Date.now(),
  };
  await saveAccount(account);
  return account;
}

/**
 * A fresh Firebase ID token, refreshing via the stored refresh token when
 * within the expiry margin. Throws kind:"auth" when re-sign-in is needed.
 */
export async function getIdToken() {
  const account = await loadAccount();
  if (!account?.refreshToken) {
    const err = new Error("Sign in with your Thothcraft account first");
    err.kind = "auth";
    throw err;
  }
  if (
    account.idToken &&
    account.idTokenExpiresAt - Date.now() > REFRESH_MARGIN_MS
  ) {
    return account.idToken;
  }
  const fresh = await refreshIdToken(account.refreshToken);
  await saveAccount({
    ...account,
    idToken: fresh.idToken,
    refreshToken: fresh.refreshToken || account.refreshToken,
    idTokenExpiresAt: Date.now() + fresh.expiresIn * 1000,
  });
  return fresh.idToken;
}

export async function signOut() {
  await saveAccount(null);
}
