import { Hono } from "hono";
import { HTTPException } from "hono/http-exception";
import { z } from "zod";
import { hashPassword } from "../lib/crypto";
import { normalizePhone, passwordSchema } from "../lib/phone";
import { validate } from "../lib/validate";
import { latestReleaseKey, revokeSessions, userCacheKey } from "../lib/cache";
import { requireAdmin } from "../middleware/auth";
import { createNotification } from "../lib/notify";
import { rateLimit } from "../middleware/ratelimit";
import { createBackup, isBackupKey, listBackups } from "../lib/backup";
import type { AppEnv, ReleaseRow } from "../types";

const now = () => Math.floor(Date.now() / 1000);

/** Admin API. Every request needs an admin console session (authenticator code) or the X-Admin-Key header. */
export const admin = new Hono<AppEnv>();
// Both credentials are long random secrets (not guessable), so the general API limit is enough.
admin.use("*", rateLimit("API_LIMITER", "admin"), requireAdmin);

// ================= Users (there is no public sign-up) =================

const createUserSchema = z.object({
  phone: z.string().trim().min(6).max(24),
  name: z.string().trim().min(1, "Name is required").max(100),
  password: passwordSchema,
});

admin.post("/users", validate(createUserSchema), async (c) => {
  const body = c.req.valid("json");
  const phone = normalizePhone(body.phone, c.env.DEFAULT_COUNTRY_CODE);
  if (!phone) throw new HTTPException(400, { message: "Enter a valid mobile number" });

  const id = crypto.randomUUID();
  const ts = now();
  try {
    await c.env.DB.prepare(
      "INSERT INTO users (id, phone, name, password_hash, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?)",
    )
      .bind(id, phone, body.name, await hashPassword(body.password), ts, ts)
      .run();
  } catch (err) {
    if (String(err).includes("UNIQUE")) throw new HTTPException(409, { message: "A user with this mobile number already exists" });
    throw err;
  }
  return c.json({ user: { id, phone, name: body.name, created_at: ts } }, 201);
});

admin.get("/users", async (c) => {
  const { results } = await c.env.DB.prepare(
    `SELECT u.id, u.phone, u.name, u.is_active, u.created_at,
            (SELECT COUNT(*) FROM sessions s WHERE s.user_id = u.id AND s.expires_at > ?) AS active_sessions
       FROM users u ORDER BY u.created_at DESC LIMIT 500`,
  )
    .bind(now())
    .all();
  return c.json({ users: results });
});

const updateUserSchema = z.object({
  name: z.string().trim().min(1).max(100).optional(),
  password: passwordSchema.optional(),
  isActive: z.boolean().optional(),
});

admin.patch("/users/:id", validate(updateUserSchema), async (c) => {
  const id = c.req.param("id");
  const body = c.req.valid("json");
  const user = await c.env.DB.prepare("SELECT id FROM users WHERE id = ?").bind(id).first();
  if (!user) throw new HTTPException(404, { message: "User not found" });

  const sets: string[] = ["updated_at = ?"];
  const args: (string | number)[] = [now()];
  if (body.name) (sets.push("name = ?"), args.push(body.name));
  if (body.password) {
    sets.push("password_hash = ?", "password_changed_at = ?", "failed_logins = 0", "locked_until = NULL");
    args.push(await hashPassword(body.password), now());
  }
  if (body.isActive !== undefined) (sets.push("is_active = ?"), args.push(body.isActive ? 1 : 0));
  await c.env.DB.prepare(`UPDATE users SET ${sets.join(", ")} WHERE id = ?`).bind(...args, id).run();

  // Password reset or disabling signs the user out everywhere.
  if (body.password || body.isActive === false) {
    const { results } = await c.env.DB.prepare("DELETE FROM sessions WHERE user_id = ? RETURNING id").bind(id).all<{ id: string }>();
    await revokeSessions(c.env, results.map((r) => r.id));
  }
  await c.env.CACHE.delete(userCacheKey(id));
  return c.json({ ok: true });
});

admin.delete("/users/:id", async (c) => {
  const id = c.req.param("id");
  if (!(await c.env.DB.prepare("SELECT 1 FROM users WHERE id = ?").bind(id).first())) {
    throw new HTTPException(404, { message: "User not found" });
  }
  // Deleting a user removes all their data (cascade), so take a backup first.
  await createBackup(c.env, "before-delete");
  const { results } = await c.env.DB.prepare("SELECT id FROM sessions WHERE user_id = ?").bind(id).all<{ id: string }>();
  const deleted = await c.env.DB.batch([
    c.env.DB.prepare("DELETE FROM sessions WHERE user_id = ?").bind(id),
    c.env.DB.prepare("DELETE FROM users WHERE id = ?").bind(id),
  ]);
  if (!deleted[1]?.meta.changes) throw new HTTPException(404, { message: "User not found" });
  await revokeSessions(c.env, results.map((r) => r.id));
  await c.env.CACHE.delete(userCacheKey(id));
  return c.json({ ok: true });
});

// Sign a user out of every device (they log in again with the same password).
admin.post("/users/:id/signout", async (c) => {
  const id = c.req.param("id");
  const { results } = await c.env.DB.prepare("DELETE FROM sessions WHERE user_id = ? RETURNING id").bind(id).all<{ id: string }>();
  await revokeSessions(c.env, results.map((r) => r.id));
  return c.json({ ok: true, signedOut: results.length });
});

// One user: devices and what they have in the app.
admin.get("/users/:id", async (c) => {
  const id = c.req.param("id");
  const db = c.env.DB;
  const [u, sessions, counts] = await db.batch([
    db.prepare(
      "SELECT id, phone, name, is_active, failed_logins, locked_until, password_changed_at, created_at, updated_at FROM users WHERE id = ?",
    ).bind(id),
    db.prepare(
      `SELECT id, device_name, platform, app_version, location, created_at, last_used_at, expires_at
         FROM sessions WHERE user_id = ? AND expires_at > ? ORDER BY last_used_at DESC`,
    ).bind(id, now()),
    db.prepare(
      `SELECT
         (SELECT COUNT(*) FROM orders WHERE user_id = ?1 AND deleted_at IS NULL) AS orders,
         (SELECT COUNT(*) FROM orders WHERE user_id = ?1 AND deleted_at IS NOT NULL) AS hiddenOrders,
         (SELECT COUNT(*) FROM parties WHERE user_id = ?1 AND kind = 'customer' AND deleted_at IS NULL) AS parties,
         (SELECT COUNT(*) FROM parties WHERE user_id = ?1 AND kind = 'supplier' AND deleted_at IS NULL) AS mills,
         (SELECT COUNT(*) FROM drivers WHERE user_id = ?1 AND deleted_at IS NULL) AS drivers,
         (SELECT COUNT(*) FROM vehicles WHERE user_id = ?1 AND deleted_at IS NULL) AS vehicles,
         (SELECT COUNT(*) FROM payments WHERE user_id = ?1 AND deleted_at IS NULL) AS payments,
         (SELECT COUNT(*) FROM fuel_entries WHERE user_id = ?1 AND deleted_at IS NULL) AS fuel,
         (SELECT MAX(created_at) FROM orders WHERE user_id = ?1) AS lastOrderAt`,
    ).bind(id),
  ]);
  const user = u?.results?.[0];
  if (!user) throw new HTTPException(404, { message: "User not found" });
  return c.json({ user, sessions: sessions?.results ?? [], counts: counts?.results?.[0] ?? {} });
});

// ================= Usage monitoring =================

admin.get("/stats", async (c) => {
  const db = c.env.DB;
  const t = now();
  const day = 24 * 3600;
  const [totals, users, perDay, versions, tables] = await db.batch([
    db.prepare(
      `SELECT
         (SELECT COUNT(*) FROM users) AS users,
         (SELECT COUNT(*) FROM users WHERE is_active = 1) AS activeUsers,
         (SELECT COUNT(*) FROM sessions WHERE expires_at > ?1) AS sessions,
         (SELECT COUNT(DISTINCT user_id) FROM sessions WHERE last_used_at > ?1 - 86400) AS seen24h,
         (SELECT COUNT(DISTINCT user_id) FROM sessions WHERE last_used_at > ?1 - 7 * 86400) AS seen7d,
         (SELECT COUNT(*) FROM orders WHERE deleted_at IS NULL) AS orders,
         (SELECT COUNT(*) FROM orders WHERE deleted_at IS NULL AND created_at > ?1 - 86400) AS orders24h,
         (SELECT COUNT(*) FROM orders WHERE deleted_at IS NULL AND created_at > ?1 - 30 * 86400) AS orders30d,
         (SELECT COUNT(*) FROM payments WHERE deleted_at IS NULL) AS payments,
         (SELECT COUNT(*) FROM fuel_entries WHERE deleted_at IS NULL) AS fuel,
         (SELECT COUNT(*) FROM parties WHERE deleted_at IS NULL) AS contacts`,
    ).bind(t),
    db.prepare(
      `SELECT u.id, u.name, u.phone, u.is_active, u.created_at,
              (SELECT COUNT(*) FROM sessions s WHERE s.user_id = u.id AND s.expires_at > ?1) AS sessions,
              (SELECT MAX(last_used_at) FROM sessions s WHERE s.user_id = u.id) AS last_seen,
              (SELECT app_version FROM sessions s WHERE s.user_id = u.id ORDER BY last_used_at DESC LIMIT 1) AS app_version,
              (SELECT COUNT(*) FROM orders o WHERE o.user_id = u.id AND o.deleted_at IS NULL) AS orders,
              (SELECT COUNT(*) FROM orders o WHERE o.user_id = u.id AND o.deleted_at IS NULL AND o.created_at > ?1 - 30 * 86400) AS orders30d,
              (SELECT MAX(created_at) FROM orders o WHERE o.user_id = u.id) AS last_order_at
         FROM users u ORDER BY last_seen IS NULL, last_seen DESC, u.created_at DESC LIMIT 500`,
    ).bind(t),
    // Orders and payments entered per day (by when they were saved), last 30 days.
    db.prepare(
      `SELECT d, SUM(o) AS orders, SUM(p) AS payments FROM (
         SELECT date(created_at, 'unixepoch', '+5 hours', '+30 minutes') AS d, 1 AS o, 0 AS p FROM orders WHERE created_at > ?1
         UNION ALL
         SELECT date(created_at, 'unixepoch', '+5 hours', '+30 minutes'), 0, 1 FROM payments WHERE created_at > ?1
       ) GROUP BY d ORDER BY d`,
    ).bind(t - 30 * day),
    db.prepare(
      `SELECT COALESCE(app_version, 'unknown') AS version, COUNT(*) AS sessions, COUNT(DISTINCT user_id) AS users
         FROM sessions WHERE expires_at > ? GROUP BY version ORDER BY users DESC`,
    ).bind(t),
    db.prepare(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name NOT LIKE '_cf_%' ORDER BY name",
    ),
  ]);
  const names = ((tables?.results ?? []) as { name: string }[]).map((r) => r.name);
  const counted = names.length
    ? await db.batch(names.map((n) => db.prepare(`SELECT COUNT(*) AS n FROM "${n.replace(/"/g, '""')}"`)))
    : [];
  return c.json({
    totals: totals?.results?.[0] ?? {},
    users: users?.results ?? [],
    perDay: perDay?.results ?? [],
    versions: versions?.results ?? [],
    database: {
      sizeBytes: counted[0]?.meta.size_after ?? null,
      tables: names.map((name, i) => ({ name, rows: (counted[i]?.results?.[0] as { n?: number } | undefined)?.n ?? 0 })),
    },
    serverTime: t,
  });
});

// ================= Database backups (private R2 bucket) =================

admin.get("/backups", async (c) => c.json({ backups: await listBackups(c.env) }));

admin.post("/backups", async (c) => c.json({ backup: await createBackup(c.env, "manual") }, 201));

const backupKey = (raw: string) => {
  const key = `backups/${raw}`;
  if (!isBackupKey(key)) throw new HTTPException(400, { message: "Invalid backup name" });
  return key;
};

admin.get("/backups/:name/download", async (c) => {
  const name = c.req.param("name");
  const obj = await c.env.BACKUPS.get(backupKey(name));
  if (!obj) throw new HTTPException(404, { message: "Backup not found" });
  return new Response(obj.body, {
    headers: {
      "Content-Type": "application/sql; charset=utf-8",
      "Content-Disposition": `attachment; filename="noolflow-${name}"`,
      "Cache-Control": "no-store",
    },
  });
});

admin.delete("/backups/:name", async (c) => {
  const key = backupKey(c.req.param("name"));
  if (!(await c.env.BACKUPS.head(key))) throw new HTTPException(404, { message: "Backup not found" });
  await c.env.BACKUPS.delete(key);
  return c.json({ ok: true });
});

// ================= App releases (in-app auto-update) =================

const createReleaseSchema = z.object({
  platform: z.enum(["android"]).default("android"),
  version: z.string().regex(/^\d+\.\d+\.\d+$/, "version must look like 1.2.3"),
  build: z.number().int().positive(),
  notes: z.string().max(2000).default(""),
  mandatory: z.boolean().default(false),
  objectKey: z.string().min(1).max(200),
  notify: z.boolean().default(true),
  sha256: z.string().regex(/^[a-f0-9]{64}$/, "sha256 must be 64 lowercase hex chars"),
});

admin.post("/releases", validate(createReleaseSchema), async (c) => {
  const r = c.req.valid("json");
  // The APK must already be uploaded to R2 (scripts/release-android.sh does this).
  const obj = await c.env.RELEASES.head(r.objectKey);
  if (!obj) throw new HTTPException(400, { message: `File ${r.objectKey} not found in the releases bucket` });

  const latest = await c.env.DB.prepare("SELECT MAX(build) AS b FROM app_releases WHERE platform = ?")
    .bind(r.platform)
    .first<{ b: number | null }>();
  if (latest?.b && r.build <= latest.b) {
    throw new HTTPException(409, { message: `Build ${r.build} must be greater than the latest published build ${latest.b}` });
  }

  const id = crypto.randomUUID();
  await c.env.DB.prepare(
    `INSERT INTO app_releases (id, platform, version, build, notes, mandatory, object_key, size, sha256, created_at)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
  )
    .bind(id, r.platform, r.version, r.build, r.notes, r.mandatory ? 1 : 0, r.objectKey, obj.size, r.sha256, now())
    .run();
  await c.env.CACHE.delete(latestReleaseKey(r.platform));

  // Tell every device about the new build (shown as a pop-up notification).
  if (r.notify) {
    await createNotification(
      c.env,
      {
        type: "update",
        title: r.mandatory ? `Update required: Noolflow ${r.version}` : `Noolflow ${r.version} is available`,
        body: r.notes.trim() ? r.notes.trim().slice(0, 240) : "Tap to update to the latest version.",
        data: { version: r.version, build: r.build, platform: r.platform, mandatory: r.mandatory },
      },
      c.executionCtx,
    );
  }
  return c.json({ release: { id, ...r, size: obj.size } }, 201);
});

admin.get("/releases", async (c) => {
  const { results } = await c.env.DB.prepare("SELECT * FROM app_releases ORDER BY created_at DESC LIMIT 100").all<ReleaseRow>();
  return c.json({ releases: results });
});

const updateReleaseSchema = z.object({ isActive: z.boolean().optional(), mandatory: z.boolean().optional() });

admin.patch("/releases/:id", validate(updateReleaseSchema), async (c) => {
  const body = c.req.valid("json");
  const rel = await c.env.DB.prepare("SELECT platform FROM app_releases WHERE id = ?").bind(c.req.param("id")).first<{ platform: string }>();
  if (!rel) throw new HTTPException(404, { message: "Release not found" });
  await c.env.DB.prepare(
    "UPDATE app_releases SET is_active = COALESCE(?, is_active), mandatory = COALESCE(?, mandatory) WHERE id = ?",
  )
    .bind(body.isActive === undefined ? null : Number(body.isActive), body.mandatory === undefined ? null : Number(body.mandatory), c.req.param("id"))
    .run();
  await c.env.CACHE.delete(latestReleaseKey(rel.platform));
  return c.json({ ok: true });
});

// ================= Notifications =================

const sendNotificationSchema = z.object({
  title: z.string().trim().min(1, "Title is required").max(80),
  body: z.string().trim().min(1, "Message is required").max(500),
  type: z.enum(["info", "alert", "update"]).default("info"),
  phone: z.string().trim().max(24).optional(), // omit to send to everyone
});

admin.post("/notifications", validate(sendNotificationSchema), async (c) => {
  const n = c.req.valid("json");
  let userId: string | null = null;
  if (n.phone) {
    const phone = normalizePhone(n.phone, c.env.DEFAULT_COUNTRY_CODE);
    if (!phone) throw new HTTPException(400, { message: "Enter a valid mobile number" });
    const user = await c.env.DB.prepare("SELECT id FROM users WHERE phone = ?").bind(phone).first<{ id: string }>();
    if (!user) throw new HTTPException(404, { message: "No user with that mobile number" });
    userId = user.id;
  }
  const created = await createNotification(c.env, { userId, type: n.type, title: n.title, body: n.body }, c.executionCtx);
  return c.json({ notification: { ...created, audience: userId ? n.phone : "everyone" } }, 201);
});

admin.get("/notifications", async (c) => {
  const { results } = await c.env.DB.prepare(
    "SELECT id, user_id, type, title, body, created_at FROM notifications ORDER BY created_at DESC LIMIT 100",
  ).all();
  return c.json({ notifications: results });
});

admin.delete("/notifications/:id", async (c) => {
  const r = await c.env.DB.prepare("DELETE FROM notifications WHERE id = ?").bind(c.req.param("id")).run();
  if (!r.meta.changes) throw new HTTPException(404, { message: "Notification not found" });
  return c.json({ ok: true });
});
