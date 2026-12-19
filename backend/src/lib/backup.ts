/**
 * Database backups: a full SQL dump (schema + every row) of the D1 database,
 * stored in the private BACKUPS R2 bucket. Restore with:
 *   npx wrangler d1 execute noolflow-db --remote --file=<backup>.sql   (into an empty database)
 */

export type BackupKind = "manual" | "auto" | "before-delete";
export type BackupInfo = { key: string; size: number; createdAt: number; kind: string; tables: number; rows: number };

const PREFIX = "backups/";
const PAGE = 500;
/** Automatic backups kept per kind; older ones are removed. Manual backups are never removed automatically. */
const KEEP: Record<string, number> = { auto: 30, "before-delete": 20 };

function sqlValue(v: unknown): string {
  if (v === null || v === undefined) return "NULL";
  if (typeof v === "number") return Number.isFinite(v) ? String(v) : "NULL";
  if (typeof v === "bigint") return v.toString();
  if (v instanceof ArrayBuffer || ArrayBuffer.isView(v)) {
    const bytes = v instanceof ArrayBuffer ? new Uint8Array(v) : new Uint8Array(v.buffer, v.byteOffset, v.byteLength);
    return `X'${[...bytes].map((b) => b.toString(16).padStart(2, "0")).join("")}'`;
  }
  if (Array.isArray(v)) return sqlValue(new Uint8Array(v as number[]));
  return `'${String(v).replace(/'/g, "''")}'`;
}

const ident = (name: string) => `"${name.replace(/"/g, '""')}"`;

/** Tables and indexes of the app (D1's internal tables can't be read and aren't needed). */
async function schema(db: D1Database) {
  const { results } = await db
    .prepare(
      `SELECT type, name, sql FROM sqlite_master
        WHERE sql IS NOT NULL AND name NOT LIKE 'sqlite_%' AND name NOT LIKE '_cf_%'
        ORDER BY CASE type WHEN 'table' THEN 0 ELSE 1 END, rowid`,
    )
    .all<{ type: string; name: string; sql: string }>();
  return results;
}

export async function dumpDatabase(db: D1Database) {
  const items = await schema(db);
  const tables = items.filter((i) => i.type === "table");
  const out: string[] = [
    `-- Noolflow database backup, ${new Date().toISOString()}`,
    "-- Restore into an empty database: npx wrangler d1 execute <db> --remote --file=<this file>",
    "PRAGMA defer_foreign_keys = true;",
  ];
  for (const t of tables) out.push(`${t.sql};`);
  let rows = 0;
  for (const t of tables) {
    for (let offset = 0; ; offset += PAGE) {
      const { results } = await db.prepare(`SELECT * FROM ${ident(t.name)} LIMIT ${PAGE} OFFSET ${offset}`).all<Record<string, unknown>>();
      for (const r of results) {
        const cols = Object.keys(r);
        out.push(`INSERT INTO ${ident(t.name)} (${cols.map(ident).join(", ")}) VALUES (${cols.map((c) => sqlValue(r[c])).join(", ")});`);
      }
      rows += results.length;
      if (results.length < PAGE) break;
    }
  }
  for (const i of items.filter((x) => x.type !== "table")) out.push(`${i.sql};`);
  return { sql: `${out.join("\n")}\n`, tables: tables.length, rows };
}

export async function createBackup(env: Env, kind: BackupKind): Promise<BackupInfo> {
  const dump = await dumpDatabase(env.DB);
  const createdAt = Math.floor(Date.now() / 1000);
  const key = `${PREFIX}${new Date(createdAt * 1000).toISOString().replace(/[:.]/g, "-")}-${kind}.sql`;
  const obj = await env.BACKUPS.put(key, dump.sql, {
    httpMetadata: { contentType: "application/sql; charset=utf-8" },
    customMetadata: { kind, tables: String(dump.tables), rows: String(dump.rows), createdAt: String(createdAt) },
  });
  return { key, size: obj.size, createdAt, kind, tables: dump.tables, rows: dump.rows };
}

export async function listBackups(env: Env): Promise<BackupInfo[]> {
  const items: BackupInfo[] = [];
  let cursor: string | undefined;
  do {
    const page = await env.BACKUPS.list({ prefix: PREFIX, cursor, include: ["customMetadata"] });
    for (const o of page.objects) {
      const m = o.customMetadata ?? {};
      items.push({
        key: o.key,
        size: o.size,
        createdAt: Number(m.createdAt) || Math.floor(o.uploaded.getTime() / 1000),
        kind: m.kind ?? "manual",
        tables: Number(m.tables) || 0,
        rows: Number(m.rows) || 0,
      });
    }
    cursor = page.truncated ? page.cursor : undefined;
  } while (cursor);
  return items.sort((a, b) => b.createdAt - a.createdAt);
}

/** Daily backup from the cron trigger; then prunes old automatic backups (see KEEP). */
export async function dailyBackup(env: Env) {
  await createBackup(env, "auto");
  const all = await listBackups(env); // newest first
  const old = Object.entries(KEEP).flatMap(([kind, keep]) => all.filter((b) => b.kind === kind).slice(keep));
  if (old.length) await env.BACKUPS.delete(old.map((b) => b.key));
}

export const isBackupKey = (key: string) => /^backups\/[\w-]+\.sql$/.test(key);
