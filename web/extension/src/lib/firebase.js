// Firebase Auth REST surface — Identity Toolkit + Secure Token.
// The desktop uses the JS SDK; a service worker speaks the same REST API
// directly. apiKey is public client config (same value the apps ship).

export const FIREBASE_CONFIG = {
  apiKey: "AIzaSyBJnUnXUCvujOiqzFynSxH3jeYTXJBEd-I",
  projectId: "thothcraft",
};

const ITK = "https://identitytoolkit.googleapis.com/v1";
const STS = "https://securetoken.googleapis.com/v1";

export async function signInWithGoogleIdToken(googleIdToken, requestUri) {
  const res = await fetch(
    `${ITK}/accounts:signInWithIdp?key=${FIREBASE_CONFIG.apiKey}`,
    {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        postBody: `id_token=${encodeURIComponent(googleIdToken)}&providerId=google.com`,
        requestUri,
        returnSecureToken: true,
        returnIdpCredential: true,
      }),
    },
  );
  const body = await res.json().catch(() => ({}));
  if (!res.ok) {
    const msg = body?.error?.message || `firebase sign-in ${res.status}`;
    throw new Error(msg);
  }
  return {
    idToken: body.idToken,
    refreshToken: body.refreshToken,
    expiresIn: Number(body.expiresIn || 3600),
    uid: body.localId,
    email: body.email || "",
    displayName: body.displayName || "",
    photoUrl: body.photoUrl || "",
  };
}

export async function refreshIdToken(refreshToken) {
  const res = await fetch(
    `${STS}/token?key=${FIREBASE_CONFIG.apiKey}`,
    {
      method: "POST",
      headers: { "Content-Type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({
        grant_type: "refresh_token",
        refresh_token: refreshToken,
      }),
    },
  );
  const body = await res.json().catch(() => ({}));
  if (!res.ok) {
    const msg = body?.error?.message || `token refresh ${res.status}`;
    const err = new Error(msg);
    err.kind = "auth";
    throw err;
  }
  return {
    idToken: body.id_token,
    refreshToken: body.refresh_token,
    expiresIn: Number(body.expires_in || 3600),
    uid: body.user_id,
  };
}
