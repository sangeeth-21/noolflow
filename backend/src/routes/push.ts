import { Hono } from "hono";
import { z } from "zod";
import { verifyAccessToken } from "../lib/jwt";
import { sessionIsActive } from "../middleware/auth";
import { pushEnabled } from "../lib/fcm";
import { validate } from "../lib/validate";
import { rateLimit } from "../middleware/ratelimit";
import type { AppEnv } from "../types";

/**
 * POST /api/push/register  { token, platform, appVersion? }
 * The app calls this on start and after sign-in/out. With a valid Bearer token the
 * device is linked to that session (personal notifications); without one it only
 * gets broadcasts.
 */
export const push = new Hono<AppEnv>();

const registerSchema = z.object({
  token: z.string().min(20).max(4096),
  platform: z.enum(["android", "ios", "web"]),
  appVersion: z.string().max(20).optional(),
});

push.post("/register", rateLimit("API_LIMITER", "push"), validate(registerSchema), async (c) => {
  const { token, platform, appVersion } = c.req.valid("json");

  let sessionId: string | null = null;
  const [scheme, bearer] = (c.req.header("Authorization") ?? "").split(" ");
  if (scheme === "Bearer" && bearer) {
    try {
      const claims = await verifyAccessToken(c.env, bearer);
      if (await sessionIsActive(c.env, claims.sid, claims.sub)) sessionId = claims.sid;
    } catch {
      /* expired/invalid: register as signed-out device */
    }
  }

  const now = Math.floor(Date.now() / 1000);
  await c.env.DB.prepare(
    `INSERT INTO push_tokens (token, session_id, platform, app_version, created_at, updated_at)
     VALUES (?, ?, ?, ?, ?, ?)
     ON CONFLICT(token) DO UPDATE SET session_id = excluded.session_id, platform = excluded.platform,
       app_version = excluded.app_version, updated_at = excluded.updated_at`,
  )
    .bind(token, sessionId, platform, appVersion ?? null, now, now)
    .run();

  return c.json({ ok: true, linked: sessionId !== null, pushEnabled: pushEnabled(c.env) });
});
