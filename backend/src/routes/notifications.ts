import { Hono } from "hono";
import { HTTPException } from "hono/http-exception";
import { verifyAccessToken } from "../lib/jwt";
import { sessionIsActive } from "../middleware/auth";
import { toPublicNotification, type NotificationRow } from "../lib/notify";
import type { AppEnv } from "../types";

const MAX_AGE_SECONDS = 30 * 24 * 3600;

/**
 * GET /api/notifications?since=<epoch seconds>
 * Broadcasts are public, so the app's background check works even while signed out.
 * With a valid Bearer token, the user's personal notifications are included too.
 */
export const notifications = new Hono<AppEnv>();

notifications.get("/", async (c) => {
  const now = Math.floor(Date.now() / 1000);
  const sinceRaw = Number(c.req.query("since") ?? 0);
  if (!Number.isFinite(sinceRaw) || sinceRaw < 0) throw new HTTPException(400, { message: "Invalid since" });
  const since = Math.max(Math.floor(sinceRaw), now - MAX_AGE_SECONDS);

  // Optional auth: a bad or expired token just means "broadcasts only".
  let userId: string | null = null;
  const [scheme, token] = (c.req.header("Authorization") ?? "").split(" ");
  if (scheme === "Bearer" && token) {
    try {
      const claims = await verifyAccessToken(c.env, token);
      if (await sessionIsActive(c.env, claims.sid, claims.sub)) userId = claims.sub;
    } catch {
      /* ignore */
    }
  }

  const { results } = await c.env.DB.prepare(
    `SELECT * FROM notifications
      WHERE created_at > ? AND (user_id IS NULL OR user_id = ?)
      ORDER BY created_at DESC LIMIT 50`,
  )
    .bind(since, userId)
    .all<NotificationRow>();

  c.header("Cache-Control", "private, no-store");
  return c.json({ notifications: results.map(toPublicNotification), serverTime: now });
});
