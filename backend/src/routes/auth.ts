import { Hono } from "hono";
import type { Context } from "hono";
import { HTTPException } from "hono/http-exception";
import { z } from "zod";
import { hashPassword, verifyPassword, randomToken, sha256Hex, getDummyHash } from "../lib/crypto";
import { signAccessToken } from "../lib/jwt";
import { cached, userCacheKey, revokeSessions } from "../lib/cache";
import { normalizePhone, passwordSchema } from "../lib/phone";
import { validate } from "../lib/validate";
import { requireAuth } from "../middleware/auth";
import { rateLimit } from "../middleware/ratelimit";
import type { AppEnv, PublicUser, UserRow } from "../types";

const MAX_FAILED_LOGINS = 5;
const LOCK_SECONDS = 15 * 60;
const USER_CACHE_TTL = 300;
const INVALID_LOGIN = "Invalid mobile number or password";

const now = () => Math.floor(Date.now() / 1000);
const short = (s: unknown, max: number) => (typeof s === "string" && s.trim() ? s.trim().slice(0, max) : null);

const deviceSchema = z
  .object({
    name: z.string().max(80).optional(),
    platform: z.string().max(20).optional(),
    appVersion: z.string().max(20).optional(),
  })
  .optional();

const loginSchema = z.object({
  phone: z.string().trim().min(6, "Enter your mobile number").max(24),
  password: z.string().min(1, "Enter your password").max(128),
  device: deviceSchema,
});
const refreshSchema = z.object({ refreshToken: z.string().min(20).max(200), appVersion: z.string().max(20).optional() });
const changePasswordSchema = z.object({ currentPassword: z.string().min(1).max(128), newPassword: passwordSchema });

const toPublic = (u: UserRow): PublicUser => ({ id: u.id, phone: u.phone, name: u.name, created_at: u.created_at });

function requestLocation(c: Context<AppEnv>) {
  const cf = c.req.raw.cf as { city?: string; country?: string } | undefined;
  return [cf?.city, cf?.country].filter(Boolean).join(", ") || null;
}

async function createSession(c: Context<AppEnv>, user: UserRow, device?: z.infer<typeof deviceSchema>) {
  const sid = crypto.randomUUID();
  const refreshToken = randomToken(32);
  const ttl = Number(c.env.REFRESH_TOKEN_TTL) || 2_592_000;
  const ts = now();
  await c.env.DB.prepare(
    `INSERT INTO sessions (id, user_id, token_hash, device_name, platform, app_version, ip, location, created_at, last_used_at, expires_at)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
  )
    .bind(
      sid,
      user.id,
      await sha256Hex(refreshToken),
      short(device?.name, 80) ?? short(c.req.header("User-Agent"), 80),
      short(device?.platform, 20),
      short(device?.appVersion, 20),
      c.req.header("CF-Connecting-IP") ?? null,
      requestLocation(c),
      ts,
      ts,
      ts + ttl,
    )
    .run();
  const access = await signAccessToken(c.env, { id: user.id, phone: user.phone, sid });
  return { accessToken: access.token, tokenType: "Bearer", expiresIn: access.expiresIn, refreshToken, sessionId: sid };
}

export const auth = new Hono<AppEnv>();

// ---------- POST /auth/login ----------
auth.post("/login", rateLimit("AUTH_LIMITER", "login"), validate(loginSchema), async (c) => {
  const { password, device } = c.req.valid("json");
  const phone = normalizePhone(c.req.valid("json").phone, c.env.DEFAULT_COUNTRY_CODE);
  if (!phone) throw new HTTPException(400, { message: "Enter a valid mobile number" });
  const user = await c.env.DB.prepare("SELECT * FROM users WHERE phone = ?").bind(phone).first<UserRow>();

  // Always run the hash, even for unknown numbers, so timing doesn't reveal which numbers exist.
  const valid = await verifyPassword(password, user?.password_hash ?? getDummyHash());
  if (!user) throw new HTTPException(401, { message: INVALID_LOGIN });

  if (user.locked_until && user.locked_until > now()) {
    const mins = Math.ceil((user.locked_until - now()) / 60);
    throw new HTTPException(423, { message: `Too many failed attempts. Try again in ${mins} minute${mins === 1 ? "" : "s"}.` });
  }

  if (!valid) {
    const failed = user.failed_logins + 1;
    const lockUntil = failed >= MAX_FAILED_LOGINS ? now() + LOCK_SECONDS : null;
    await c.env.DB.prepare("UPDATE users SET failed_logins = ?, locked_until = ?, updated_at = ? WHERE id = ?")
      .bind(lockUntil ? 0 : failed, lockUntil, now(), user.id)
      .run();
    throw new HTTPException(401, { message: INVALID_LOGIN });
  }

  if (!user.is_active) throw new HTTPException(403, { message: "This account has been disabled. Contact your administrator." });

  if (user.failed_logins > 0 || user.locked_until) {
    await c.env.DB.prepare("UPDATE users SET failed_logins = 0, locked_until = NULL, updated_at = ? WHERE id = ?")
      .bind(now(), user.id)
      .run();
  }

  return c.json({ user: toPublic(user), ...(await createSession(c, user, device)) });
});

// ---------- POST /auth/refresh  (rotates the refresh token, same session) ----------
auth.post("/refresh", rateLimit("AUTH_LIMITER", "refresh"), validate(refreshSchema), async (c) => {
  const body = c.req.valid("json");
  const ttl = Number(c.env.REFRESH_TOKEN_TTL) || 2_592_000;
  const newToken = randomToken(32);
  const ts = now();

  // Atomic swap: the old token works exactly once, even under concurrent requests.
  const session = await c.env.DB.prepare(
    `UPDATE sessions
        SET token_hash = ?, last_used_at = ?, expires_at = ?, app_version = COALESCE(?, app_version)
      WHERE token_hash = ? AND expires_at > ?
      RETURNING id, user_id`,
  )
    .bind(await sha256Hex(newToken), ts, ts + ttl, short(body.appVersion, 20), await sha256Hex(body.refreshToken), ts)
    .first<{ id: string; user_id: string }>();
  if (!session) throw new HTTPException(401, { message: "Session expired. Please sign in again." });

  const user = await c.env.DB.prepare("SELECT id, phone, is_active FROM users WHERE id = ?")
    .bind(session.user_id)
    .first<Pick<UserRow, "id" | "phone" | "is_active">>();
  if (!user || !user.is_active) {
    await c.env.DB.prepare("DELETE FROM sessions WHERE id = ?").bind(session.id).run();
    throw new HTTPException(401, { message: "Session expired. Please sign in again." });
  }

  const access = await signAccessToken(c.env, { id: user.id, phone: user.phone, sid: session.id });
  return c.json({ accessToken: access.token, tokenType: "Bearer", expiresIn: access.expiresIn, refreshToken: newToken, sessionId: session.id });
});

// ---------- Everything below requires a signed-in user ----------
auth.use("/logout", requireAuth);
auth.use("/me", requireAuth);
auth.use("/change-password", requireAuth);
auth.use("/sessions", requireAuth);
auth.use("/sessions/*", requireAuth);

// ---------- POST /auth/logout  (this device) ----------
auth.post("/logout", async (c) => {
  const { id, sid } = c.get("user");
  await c.env.DB.prepare("DELETE FROM sessions WHERE id = ? AND user_id = ?").bind(sid, id).run();
  await revokeSessions(c.env, [sid]);
  return c.json({ ok: true });
});

// ---------- GET /auth/me  (cached in KV) ----------
auth.get("/me", async (c) => {
  const { id } = c.get("user");
  const user = await cached<PublicUser>(c.env.CACHE, userCacheKey(id), USER_CACHE_TTL, () =>
    c.env.DB.prepare("SELECT id, phone, name, created_at FROM users WHERE id = ? AND is_active = 1").bind(id).first<PublicUser>(),
  );
  if (!user) throw new HTTPException(401, { message: "Account not found" });
  c.header("Cache-Control", "private, no-store");
  return c.json({ user });
});

// ---------- POST /auth/change-password  (signs out all other devices) ----------
auth.post("/change-password", rateLimit("AUTH_LIMITER", "change-password"), validate(changePasswordSchema), async (c) => {
  const { id, sid } = c.get("user");
  const { currentPassword, newPassword } = c.req.valid("json");
  const user = await c.env.DB.prepare("SELECT * FROM users WHERE id = ?").bind(id).first<UserRow>();
  if (!user) throw new HTTPException(401, { message: "Account not found" });
  if (!(await verifyPassword(currentPassword, user.password_hash))) {
    throw new HTTPException(400, { message: "Current password is incorrect" });
  }
  if (currentPassword === newPassword) throw new HTTPException(400, { message: "New password must be different" });

  const others = await c.env.DB.prepare("SELECT id FROM sessions WHERE user_id = ? AND id != ?").bind(id, sid).all<{ id: string }>();
  await c.env.DB.batch([
    c.env.DB.prepare("UPDATE users SET password_hash = ?, password_changed_at = ?, updated_at = ? WHERE id = ?").bind(
      await hashPassword(newPassword), now(), now(), id,
    ),
    c.env.DB.prepare("DELETE FROM sessions WHERE user_id = ? AND id != ?").bind(id, sid),
  ]);
  await revokeSessions(c.env, others.results.map((r) => r.id));
  return c.json({ ok: true, signedOutDevices: others.results.length });
});

// ---------- GET /auth/sessions  (signed-in devices) ----------
auth.get("/sessions", async (c) => {
  const { id, sid } = c.get("user");
  const { results } = await c.env.DB.prepare(
    `SELECT id, device_name, platform, app_version, location, created_at, last_used_at
       FROM sessions WHERE user_id = ? AND expires_at > ? ORDER BY last_used_at DESC`,
  )
    .bind(id, now())
    .all<{ id: string; device_name: string | null; platform: string | null; app_version: string | null; location: string | null; created_at: number; last_used_at: number }>();
  c.header("Cache-Control", "private, no-store");
  return c.json({
    sessions: results.map((s) => ({
      id: s.id,
      deviceName: s.device_name ?? "Unknown device",
      platform: s.platform,
      appVersion: s.app_version,
      location: s.location,
      createdAt: s.created_at,
      lastUsedAt: s.last_used_at,
      current: s.id === sid,
    })),
  });
});

// ---------- POST /auth/sessions/revoke-others ----------
auth.post("/sessions/revoke-others", async (c) => {
  const { id, sid } = c.get("user");
  const { results } = await c.env.DB.prepare("DELETE FROM sessions WHERE user_id = ? AND id != ? RETURNING id")
    .bind(id, sid)
    .all<{ id: string }>();
  await revokeSessions(c.env, results.map((r) => r.id));
  return c.json({ ok: true, signedOutDevices: results.length });
});

// ---------- DELETE /auth/sessions/:id ----------
auth.delete("/sessions/:id", async (c) => {
  const { id } = c.get("user");
  const target = c.req.param("id");
  const deleted = await c.env.DB.prepare("DELETE FROM sessions WHERE id = ? AND user_id = ? RETURNING id")
    .bind(target, id)
    .first<{ id: string }>();
  if (!deleted) throw new HTTPException(404, { message: "Session not found" });
  await revokeSessions(c.env, [target]);
  return c.json({ ok: true });
});
