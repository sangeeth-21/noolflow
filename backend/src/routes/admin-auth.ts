import { Hono } from "hono";
import { HTTPException } from "hono/http-exception";
import { z } from "zod";
import { randomToken, sha256Hex } from "../lib/crypto";
import { matchTotp } from "../lib/totp";
import { validate } from "../lib/validate";
import { rateLimit } from "../middleware/ratelimit";
import type { AppEnv } from "../types";

const now = () => Math.floor(Date.now() / 1000);
/** How long a signed-in console stays open. */
export const ADMIN_SESSION_TTL = 12 * 3600;
/** Every 5 wrong codes lock sign-in; the lock doubles each time (15 min, 30 min, … up to 24 h) until a right code. */
const FAILS_PER_LOCK = 5;
const lockSeconds = (fails: number) => Math.min(900 * 2 ** (fails / FAILS_PER_LOCK - 1), 86400);

/** Admin console sign-in with a 6-digit code from an authenticator app (Authy). */
export const adminAuth = new Hono<AppEnv>();

adminAuth.post("/login", rateLimit("AUTH_LIMITER", "admin-login"), validate(z.object({ code: z.string().trim().max(10) })), async (c) => {
  const secret = c.env.ADMIN_TOTP_SECRET;
  if (!secret) throw new HTTPException(503, { message: "Authenticator sign-in is not set up" });
  const db = c.env.DB;
  const t = now();
  const state = await db.prepare("SELECT last_step, fail_count, locked_until FROM admin_totp WHERE id = 1")
    .first<{ last_step: number; fail_count: number; locked_until: number }>();
  if (!state) throw new HTTPException(503, { message: "Authenticator sign-in is not set up" });
  if (state.locked_until > t) {
    const mins = Math.ceil((state.locked_until - t) / 60);
    throw new HTTPException(429, { message: `Too many wrong codes. Try again in ${mins} min.` });
  }

  const step = await matchTotp(secret, c.req.valid("json").code.replace(/\s/g, ""));
  // Claim the step atomically: a code (or an older one) can only be used once.
  const claimed = step !== null && (await db.prepare(
    "UPDATE admin_totp SET last_step = ?1, fail_count = 0, locked_until = 0 WHERE id = 1 AND last_step < ?1 RETURNING id",
  ).bind(step).first()) !== null;

  if (!claimed && step !== null) {
    // A real code that was already used: refuse, but it isn't a guess, so it doesn't count toward the lock.
    throw new HTTPException(401, { message: "That code was already used. Wait for the next one." });
  }
  if (!claimed) {
    const fails = state.fail_count + 1;
    const lock = fails % FAILS_PER_LOCK === 0 ? t + lockSeconds(fails) : 0;
    await db.prepare("UPDATE admin_totp SET fail_count = ?, locked_until = ? WHERE id = 1").bind(fails, lock).run();
    throw new HTTPException(401, { message: "That code is not correct." });
  }

  const token = randomToken();
  await db.batch([
    db.prepare("DELETE FROM admin_sessions WHERE expires_at <= ?").bind(t),
    db.prepare("INSERT INTO admin_sessions (token_hash, created_at, expires_at, ip, user_agent) VALUES (?, ?, ?, ?, ?)")
      .bind(await sha256Hex(token), t, t + ADMIN_SESSION_TTL, c.req.header("CF-Connecting-IP") ?? null, (c.req.header("User-Agent") ?? "").slice(0, 200)),
  ]);
  return c.json({ token, expiresAt: t + ADMIN_SESSION_TTL });
});

adminAuth.post("/logout", async (c) => {
  const [scheme, token] = (c.req.header("Authorization") ?? "").split(" ");
  if (scheme === "Bearer" && token) {
    await c.env.DB.prepare("DELETE FROM admin_sessions WHERE token_hash = ?").bind(await sha256Hex(token)).run();
  }
  return c.json({ ok: true });
});
