import { Hono } from "hono";
import { cors } from "hono/cors";
import { secureHeaders } from "hono/secure-headers";
import { bodyLimit } from "hono/body-limit";
import { requestId } from "hono/request-id";
import { timing } from "hono/timing";
import { HTTPException } from "hono/http-exception";
import { auth } from "./routes/auth";
import { admin } from "./routes/admin";
import { adminAuth } from "./routes/admin-auth";
import { app as appUpdates } from "./routes/app";
import { notifications } from "./routes/notifications";
import { push } from "./routes/push";
import { ledger } from "./routes/ledger";
import { rateLimit } from "./middleware/ratelimit";
import { dailyBackup } from "./lib/backup";
import type { AppEnv } from "./types";

const app = new Hono<AppEnv>();

// ---------- Global middleware ----------
app.use("*", requestId());
app.use("*", timing());
app.use(
  "*",
  secureHeaders({
    strictTransportSecurity: "max-age=63072000; includeSubDomains; preload",
    xFrameOptions: "DENY",
    referrerPolicy: "no-referrer",
    contentSecurityPolicy: { defaultSrc: ["'none'"], frameAncestors: ["'none'"] },
  }),
);
app.use("*", (c, next) =>
  cors({
    origin: (origin) => (c.env.ALLOWED_ORIGINS.split(",").map((s) => s.trim()).includes(origin) ? origin : null),
    allowMethods: ["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"],
    allowHeaders: ["Content-Type", "Authorization"],
    maxAge: 86400,
    credentials: true,
  })(c, next),
);
app.use("*", bodyLimit({ maxSize: 64 * 1024, onError: (c) => c.json({ error: "payload_too_large" }, 413) }));
app.use("/api/*", rateLimit("API_LIMITER", "api"));

// Structured JSON request logs (picked up by Workers Logs)
app.use("*", async (c, next) => {
  const start = Date.now();
  await next();
  console.log(
    JSON.stringify({
      requestId: c.get("requestId"),
      method: c.req.method,
      path: c.req.path,
      status: c.res.status,
      ms: Date.now() - start,
      colo: (c.req.raw.cf?.colo as string | undefined) ?? null,
    }),
  );
});

// ---------- Routes ----------
app.get("/", (c) => c.json({ name: "noolflow-api", status: "ok" }));

app.get("/health", async (c) => {
  const db = await c.env.DB.prepare("SELECT 1 AS ok").first<{ ok: number }>().catch(() => null);
  const healthy = db?.ok === 1;
  return c.json({ status: healthy ? "ok" : "degraded", db: healthy ? "up" : "down", time: new Date().toISOString() }, healthy ? 200 : 503);
});

app.route("/api/auth", auth);
app.route("/api/admin-auth", adminAuth);
app.route("/api/admin", admin);
app.route("/api/app", appUpdates);
app.route("/api/notifications", notifications);
app.route("/api/push", push);
app.route("/api/ledger", ledger);

// ---------- Errors ----------
const errorCode = (status: number) =>
  ({ 400: "bad_request", 401: "unauthorized", 403: "forbidden", 404: "not_found", 409: "conflict", 413: "payload_too_large", 423: "locked", 429: "rate_limited" })[status] ?? "error";

app.notFound((c) => c.json({ error: "not_found", message: "Route not found" }, 404));

app.onError((err, c) => {
  if (err instanceof HTTPException) {
    // Headers already set via c.header() (e.g. Retry-After) are kept by c.json().
    return c.json({ error: errorCode(err.status), message: err.message }, err.status);
  }
  console.error(JSON.stringify({ requestId: c.get("requestId"), error: String(err), stack: (err as Error).stack }));
  return c.json({ error: "internal_error", message: "Something went wrong", requestId: c.get("requestId") }, 500);
});

export default {
  fetch: app.fetch,
  // Daily: clean up expired sessions and back up the database
  async scheduled(_controller, env, ctx) {
    ctx.waitUntil(
      env.DB.batch([
        env.DB.prepare("DELETE FROM sessions WHERE expires_at < ?").bind(Math.floor(Date.now() / 1000)),
        // Notifications older than 30 days are never delivered, so drop them.
        env.DB.prepare("DELETE FROM notifications WHERE created_at < ?").bind(Math.floor(Date.now() / 1000) - 30 * 24 * 3600),
      ]),
    );
    // Daily database backup to the private BACKUPS bucket (newest 30 automatic backups are kept).
    ctx.waitUntil(dailyBackup(env).catch((e) => console.error(JSON.stringify({ job: "dailyBackup", error: String(e) }))));
  },
} satisfies ExportedHandler<Env>;
