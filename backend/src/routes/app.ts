import { Hono } from "hono";
import { HTTPException } from "hono/http-exception";
import { cached, latestReleaseKey } from "../lib/cache";
import type { AppEnv, ReleaseRow } from "../types";

/** Public endpoints the mobile app uses to update itself. */
export const app = new Hono<AppEnv>();

const PLATFORMS = new Set(["android"]);

// GET /api/app/latest?platform=android&build=3
app.get("/latest", async (c) => {
  const platform = c.req.query("platform") ?? "android";
  const build = Number(c.req.query("build") ?? 0);
  if (!PLATFORMS.has(platform)) throw new HTTPException(400, { message: "Unsupported platform" });
  if (!Number.isInteger(build) || build < 0) throw new HTTPException(400, { message: "Invalid build number" });

  const latest = await cached<ReleaseRow>(c.env.CACHE, latestReleaseKey(platform), 60, () =>
    c.env.DB.prepare("SELECT * FROM app_releases WHERE platform = ? AND is_active = 1 ORDER BY build DESC LIMIT 1")
      .bind(platform)
      .first<ReleaseRow>(),
  );

  if (!latest || latest.build <= build) {
    return c.json({ updateAvailable: false, latest: latest ? { version: latest.version, build: latest.build } : null });
  }

  // Mandatory if ANY release newer than the installed one is mandatory (you can't skip a required update).
  const mandatory = await c.env.DB.prepare(
    "SELECT 1 FROM app_releases WHERE platform = ? AND is_active = 1 AND build > ? AND mandatory = 1 LIMIT 1",
  )
    .bind(platform, build)
    .first();

  const origin = new URL(c.req.url).origin;
  return c.json({
    updateAvailable: true,
    mandatory: Boolean(mandatory),
    latest: {
      version: latest.version,
      build: latest.build,
      notes: latest.notes,
      size: latest.size,
      sha256: latest.sha256,
      publishedAt: latest.created_at,
      downloadUrl: `${origin}/api/app/download/${latest.id}`,
    },
  });
});

// GET /api/app/download/:id  -> streams the APK straight from R2
app.get("/download/:id", async (c) => {
  const rel = await c.env.DB.prepare("SELECT * FROM app_releases WHERE id = ? AND is_active = 1")
    .bind(c.req.param("id"))
    .first<ReleaseRow>();
  if (!rel) throw new HTTPException(404, { message: "Release not found" });

  const obj = await c.env.RELEASES.get(rel.object_key);
  if (!obj) throw new HTTPException(404, { message: "Release file missing" });

  return new Response(obj.body, {
    headers: {
      "Content-Type": "application/vnd.android.package-archive",
      "Content-Length": String(obj.size),
      "Content-Disposition": `attachment; filename="noolflow-${rel.version}.apk"`,
      ETag: obj.httpEtag,
      // Each release id is immutable, so it can be cached at the edge forever.
      "Cache-Control": "public, max-age=31536000, immutable",
      "X-Content-SHA256": rel.sha256,
    },
  });
});
