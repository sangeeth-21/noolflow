import { sign, verify } from "hono/jwt";
import type { AuthUser } from "../types";

export type AccessClaims = {
  sub: string;
  phone: string;
  sid: string; // session (device) id
  iat: number;
  exp: number;
  typ: "access";
};

export async function signAccessToken(env: Env, user: AuthUser) {
  const now = Math.floor(Date.now() / 1000);
  const ttl = Number(env.ACCESS_TOKEN_TTL) || 900;
  const claims: AccessClaims = { sub: user.id, phone: user.phone, sid: user.sid, iat: now, exp: now + ttl, typ: "access" };
  return { token: await sign(claims, env.JWT_SECRET, "HS256"), expiresIn: ttl };
}

export async function verifyAccessToken(env: Env, token: string): Promise<AccessClaims> {
  const payload = await verify(token, env.JWT_SECRET, "HS256");
  if (payload.typ !== "access" || typeof payload.sub !== "string" || typeof payload.sid !== "string") {
    throw new Error("invalid token");
  }
  return payload as AccessClaims;
}
