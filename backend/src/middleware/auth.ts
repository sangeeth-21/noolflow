import { createMiddleware } from "hono/factory";
import { HTTPException } from "hono/http-exception";
import { verifyAccessToken } from "../lib/jwt";
import { sha256Hex } from "../lib/crypto";
import type { AppEnv } from "../types";

/**
 * Is this session still signed in (and the account enabled)? Checked in D1, which
 * is strongly consistent, so sign-out / disable takes effect on the very next request.
 * (Workers KV is eventually consistent and caches misses at the edge for ~60 s.)
 */
export async function sessionIsActive(env: Env, sid: string, userId: string) {
  const row = await env.DB.prepare(
    `SELECT 1 FROM sessions s JOIN users u ON u.id = s.user_id
      WHERE s.id = ? AND s.user_id = ? AND s.expires_at > ? AND u.is_active = 1`,
  )
    .bind(sid, userId, Math.floor(Date.now() / 1000))
    .first();
  return row !== null;
}

/** Requires a valid Bearer access token whose session is still signed in. */
export const requireAuth = createMiddleware<AppEnv>(async (c, next) => {
  const header = c.req.header("Authorization") ?? "";
  const [scheme, token] = header.split(" ");
  if (scheme !== "Bearer" || !token) throw new HTTPException(401, { message: "Missing bearer token" });

  let claims;
  try {
    claims = await verifyAccessToken(c.env, token);
  } catch {
    throw new HTTPException(401, { message: "Invalid or expired token" });
  }

  if (!(await sessionIsActive(c.env, claims.sid, claims.sub))) {
    throw new HTTPException(401, { message: "Session signed out" });
  }

  c.set("user", { id: claims.sub, phone: claims.phone, sid: claims.sid });
  await next();
});

/**
 * Admin-only routes. Either:
 *  - the admin console: `Authorization: Bearer <token>` from an authenticator-code sign-in (/api/admin-auth/login), or
 *  - scripts: the `X-Admin-Key` header matching the ADMIN_KEY secret.
 */
export const requireAdmin = createMiddleware<AppEnv>(async (c, next) => {
  const [scheme, token] = (c.req.header("Authorization") ?? "").split(" ");
  if (scheme === "Bearer" && token) {
    const ok = await c.env.DB.prepare("SELECT 1 FROM admin_sessions WHERE token_hash = ? AND expires_at > ?")
      .bind(await sha256Hex(token), Math.floor(Date.now() / 1000))
      .first();
    if (!ok) throw new HTTPException(401, { message: "Admin session expired. Sign in again." });
    return next();
  }
  const provided = c.req.header("X-Admin-Key") ?? "";
  if (!c.env.ADMIN_KEY || !provided) throw new HTTPException(401, { message: "Admin sign-in required" });
  // Compare fixed-length digests in constant time.
  const enc = new TextEncoder();
  const [a, b] = await Promise.all([sha256Hex(provided), sha256Hex(c.env.ADMIN_KEY)]);
  if (!crypto.subtle.timingSafeEqual(enc.encode(a), enc.encode(b))) {
    throw new HTTPException(401, { message: "Invalid admin key" });
  }
  await next();
});
