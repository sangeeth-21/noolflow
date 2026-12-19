import { createMiddleware } from "hono/factory";
import { HTTPException } from "hono/http-exception";
import type { AppEnv } from "../types";

type LimiterName = "AUTH_LIMITER" | "API_LIMITER";

/** Cloudflare-native rate limiting keyed by client IP (+ route scope). */
export const rateLimit = (limiter: LimiterName, scope: string) =>
  createMiddleware<AppEnv>(async (c, next) => {
    const ip = c.req.header("CF-Connecting-IP") ?? "unknown";
    const { success } = await c.env[limiter].limit({ key: `${scope}:${ip}` });
    if (!success) {
      c.header("Retry-After", "60");
      throw new HTTPException(429, { message: "Too many requests, slow down" });
    }
    await next();
  });
