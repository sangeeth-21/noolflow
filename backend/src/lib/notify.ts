import { sendPush, pushEnabled } from "./fcm";

export type NotificationType = "info" | "update" | "alert";

export type NotificationRow = {
  id: string;
  user_id: string | null;
  type: NotificationType;
  title: string;
  body: string;
  data: string | null;
  created_at: number;
};

type WaitUntil = { waitUntil(p: Promise<unknown>): void };

/**
 * Store a notification (the in-app inbox / polling source) and push it through
 * Firebase so it pops up even when the app is closed. Push runs after the response.
 */
export async function createNotification(
  env: Env,
  n: { userId?: string | null; type?: NotificationType; title: string; body: string; data?: Record<string, unknown> },
  ctx?: WaitUntil,
) {
  const id = crypto.randomUUID();
  const createdAt = Math.floor(Date.now() / 1000);
  const type = n.type ?? "info";
  await env.DB.prepare(
    "INSERT INTO notifications (id, user_id, type, title, body, data, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
  )
    .bind(id, n.userId ?? null, type, n.title, n.body, n.data ? JSON.stringify(n.data) : null, createdAt)
    .run();

  const push = pushEnabled(env);
  if (push) {
    const job = deliverPush(env, { id, type, title: n.title, body: n.body, data: n.data }, n.userId ?? null).catch((e) =>
      console.error(JSON.stringify({ fcm: "push failed", id, error: String(e) })),
    );
    if (ctx) ctx.waitUntil(job);
    else await job;
  }
  return { id, createdAt, push };
}

async function deliverPush(
  env: Env,
  m: { id: string; type: string; title: string; body: string; data?: Record<string, unknown> },
  userId: string | null,
) {
  if (!userId) {
    const r = await sendPush(env, m, "broadcast");
    console.log(JSON.stringify({ fcm: "broadcast", id: m.id, sent: r.sent }));
    return;
  }
  // Personal: only devices where this user is still signed in.
  const { results } = await env.DB.prepare(
    `SELECT pt.token FROM push_tokens pt
       JOIN sessions s ON s.id = pt.session_id
      WHERE s.user_id = ? AND s.expires_at > ?`,
  )
    .bind(userId, Math.floor(Date.now() / 1000))
    .all<{ token: string }>();
  if (!results.length) return;
  const r = await sendPush(env, m, results.map((t) => t.token));
  if (r.invalid.length) {
    await env.DB.batch(r.invalid.map((t) => env.DB.prepare("DELETE FROM push_tokens WHERE token = ?").bind(t)));
  }
  console.log(JSON.stringify({ fcm: "personal", id: m.id, sent: r.sent, removed: r.invalid.length }));
}

export const toPublicNotification = (r: NotificationRow) => ({
  id: r.id,
  type: r.type,
  title: r.title,
  body: r.body,
  data: r.data ? (JSON.parse(r.data) as Record<string, unknown>) : null,
  personal: r.user_id !== null,
  createdAt: r.created_at,
});
