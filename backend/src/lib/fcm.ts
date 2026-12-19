// Firebase Cloud Messaging (HTTP v1) sender for Workers.
// Needs the FCM_SERVICE_ACCOUNT secret (the service-account JSON from Firebase).
// When it isn't set, push is skipped and apps still get notifications by polling.

type ServiceAccount = { project_id: string; client_email: string; private_key: string };

export type PushMessage = {
  id: string;
  type: string;
  title: string;
  body: string;
  data?: Record<string, unknown> | null;
};

/** All app installs subscribe to this topic, so a broadcast is a single request. */
export const BROADCAST_TOPIC = "all";
const TOKEN_CACHE_KEY = "fcm:access-token";

function serviceAccount(env: Env): ServiceAccount | null {
  const raw = env.FCM_SERVICE_ACCOUNT;
  if (!raw) return null;
  try {
    const sa = JSON.parse(raw) as ServiceAccount;
    return sa.project_id && sa.client_email && sa.private_key ? sa : null;
  } catch {
    console.error(JSON.stringify({ fcm: "FCM_SERVICE_ACCOUNT is not valid JSON" }));
    return null;
  }
}

export const pushEnabled = (env: Env) => serviceAccount(env) !== null;

const b64url = (data: ArrayBuffer | Uint8Array | string) => {
  const bytes = typeof data === "string" ? new TextEncoder().encode(data) : new Uint8Array(data);
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
};

async function importPrivateKey(pem: string) {
  const body = pem.replace(/-----(BEGIN|END) PRIVATE KEY-----/g, "").replace(/\s+/g, "");
  const der = Uint8Array.from(atob(body), (c) => c.charCodeAt(0));
  return crypto.subtle.importKey("pkcs8", der, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"]);
}

/** OAuth access token for FCM, cached in KV for ~50 minutes. */
async function accessToken(env: Env, sa: ServiceAccount): Promise<string> {
  const cached = await env.CACHE.get(TOKEN_CACHE_KEY);
  if (cached) return cached;

  const now = Math.floor(Date.now() / 1000);
  const header = b64url(JSON.stringify({ alg: "RS256", typ: "JWT" }));
  const claims = b64url(
    JSON.stringify({
      iss: sa.client_email,
      scope: "https://www.googleapis.com/auth/firebase.messaging",
      aud: "https://oauth2.googleapis.com/token",
      iat: now,
      exp: now + 3600,
    }),
  );
  const key = await importPrivateKey(sa.private_key);
  const sig = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(`${header}.${claims}`));
  const assertion = `${header}.${claims}.${b64url(sig)}`;

  const res = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion }),
  });
  if (!res.ok) throw new Error(`FCM auth failed: ${res.status} ${await res.text()}`);
  const { access_token, expires_in } = (await res.json()) as { access_token: string; expires_in: number };
  await env.CACHE.put(TOKEN_CACHE_KEY, access_token, { expirationTtl: Math.max(60, Math.min(expires_in, 3600) - 600) });
  return access_token;
}

function buildMessage(target: { token: string } | { topic: string }, m: PushMessage) {
  return {
    message: {
      ...target,
      // Shown by Android itself when the app is closed or in the background.
      notification: { title: m.title, body: m.body },
      // Lets the app de-duplicate and route taps (e.g. "update" opens the updater).
      data: { id: m.id, type: m.type, title: m.title, body: m.body, data: m.data ? JSON.stringify(m.data) : "" },
      android: {
        priority: "HIGH",
        ttl: "86400s",
        notification: {
          channel_id: "noolflow_general",
          icon: "ic_stat_noolflow",
          color: "#FE4302",
          tag: m.id,
        },
      },
    },
  };
}

/**
 * Send one notification: to every install (topic) or to specific device tokens.
 * Returns tokens FCM reports as no longer valid, so the caller can delete them.
 */
export async function sendPush(env: Env, m: PushMessage, tokens: string[] | "broadcast"): Promise<{ sent: number; invalid: string[] }> {
  const sa = serviceAccount(env);
  if (!sa) return { sent: 0, invalid: [] };

  const auth = await accessToken(env, sa);
  const url = `https://fcm.googleapis.com/v1/projects/${sa.project_id}/messages:send`;
  const send = (target: { token: string } | { topic: string }) =>
    fetch(url, {
      method: "POST",
      headers: { Authorization: `Bearer ${auth}`, "Content-Type": "application/json" },
      body: JSON.stringify(buildMessage(target, m)),
    });

  if (tokens === "broadcast") {
    const res = await send({ topic: BROADCAST_TOPIC });
    if (!res.ok) console.error(JSON.stringify({ fcm: "topic send failed", status: res.status, body: await res.text() }));
    return { sent: res.ok ? 1 : 0, invalid: [] };
  }

  const invalid: string[] = [];
  let sent = 0;
  // Small batches keep us well inside Workers' concurrent-subrequest limits.
  for (let i = 0; i < tokens.length; i += 6) {
    const batch = tokens.slice(i, i + 6);
    const results = await Promise.all(batch.map((token) => send({ token })));
    for (let j = 0; j < results.length; j++) {
      const res = results[j]!;
      if (res.ok) {
        sent++;
        continue;
      }
      const text = await res.text();
      if (res.status === 404 || text.includes("UNREGISTERED") || text.includes("INVALID_ARGUMENT")) invalid.push(batch[j]!);
      else console.error(JSON.stringify({ fcm: "token send failed", status: res.status, body: text.slice(0, 300) }));
    }
  }
  return { sent, invalid };
}
