import { Hono } from "hono";
import type { Context } from "hono";
import { HTTPException } from "hono/http-exception";
import { z } from "zod";
import { normalizePhone } from "../lib/phone";
import { validate } from "../lib/validate";
import { requireAuth } from "../middleware/auth";
import type { AppEnv } from "../types";
import { orders, orderTotals } from "./orders";
import { accounts } from "./accounts";
import { fuel } from "./fuel";

/**
 * Transport ledger: customers, suppliers, drivers and vehicles.
 * Every query is scoped to the signed-in user (c.get("user").id), so users
 * never see each other's records.
 */
export const ledger = new Hono<AppEnv>();
ledger.use("*", requireAuth);
// Orders live under /api/ledger/orders and inherit the auth above.
ledger.route("/orders", orders);
// Fuel filled at petrol bunks (same auth scope).
ledger.route("/fuel", fuel);
// Payments, party statements and balances (same auth scope).
ledger.route("/", accounts);

const now = () => Math.floor(Date.now() / 1000);
const MAX_LIST = 1000;

// Optional text: trims, turns "" into null.
const optText = (max: number) =>
  z
    .string()
    .trim()
    .max(max)
    .optional()
    .nullable()
    .transform((v) => (v ? v : null));

const name = z.string().trim().min(1, "Name is required").max(100, "Name is too long");
const phoneRaw = z.string().trim().min(6, "Enter a valid mobile number").max(24);

function phoneOrThrow(c: Context<AppEnv>, raw: string) {
  const p = normalizePhone(raw, c.env.DEFAULT_COUNTRY_CODE);
  if (!p) throw new HTTPException(400, { message: "Enter a valid mobile number" });
  return p;
}

/** Search across a few columns with LIKE, escaping wildcards. */
function searchClause(q: string | undefined, cols: string[]) {
  const term = (q ?? "").trim().slice(0, 60);
  if (!term) return { sql: "", args: [] as string[] };
  const like = `%${term.replace(/[\\%_]/g, (m) => `\\${m}`)}%`;
  return { sql: ` AND (${cols.map((col) => `${col} LIKE ? ESCAPE '\\'`).join(" OR ")})`, args: cols.map(() => like) };
}

function uniqueViolation(err: unknown, message: string): never {
  if (String(err).includes("UNIQUE")) throw new HTTPException(409, { message });
  throw err;
}

// ======================= Customers & suppliers =======================

type PartyRow = {
  id: string;
  kind: "customer" | "supplier";
  name: string;
  phone: string;
  address: string | null;
  notes: string | null;
  created_at: number;
  updated_at: number;
};

const partySchema = z.object({ name, phone: phoneRaw, address: optText(300), notes: optText(500) });
const partyPatchSchema = partySchema.partial();

const toParty = (r: PartyRow) => ({
  id: r.id,
  name: r.name,
  phone: r.phone,
  address: r.address,
  notes: r.notes,
  createdAt: r.created_at,
  updatedAt: r.updated_at,
});

function mountParties(path: string, kind: "customer" | "supplier") {
  // Names shown to users: customers are "parties", suppliers are "mills".
  const label = kind === "customer" ? "party" : "mill";

  ledger.get(path, async (c) => {
    const s = searchClause(c.req.query("q"), ["name", "phone", "address"]);
    const { results } = await c.env.DB.prepare(
      `SELECT * FROM parties WHERE user_id = ? AND kind = ? AND deleted_at IS NULL${s.sql} ORDER BY name COLLATE NOCASE LIMIT ${MAX_LIST}`,
    )
      .bind(c.get("user").id, kind, ...s.args)
      .all<PartyRow>();
    return c.json({ items: results.map(toParty) });
  });

  ledger.post(path, validate(partySchema), async (c) => {
    const b = c.req.valid("json");
    const row: PartyRow = {
      id: crypto.randomUUID(),
      kind,
      name: b.name,
      phone: phoneOrThrow(c, b.phone),
      address: b.address,
      notes: b.notes,
      created_at: now(),
      updated_at: now(),
    };
    // Adding back a hidden party (same mobile number) brings it back with its history.
    const saved = await c.env.DB.prepare(
      `INSERT INTO parties (id, user_id, kind, name, phone, address, notes, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
       ON CONFLICT (user_id, kind, phone) DO UPDATE SET
         name = excluded.name, address = excluded.address, notes = excluded.notes,
         updated_at = excluded.updated_at, deleted_at = NULL
       WHERE parties.deleted_at IS NOT NULL
       RETURNING *`,
    )
      .bind(row.id, c.get("user").id, kind, row.name, row.phone, row.address, row.notes, row.created_at, row.updated_at)
      .first<PartyRow>();
    if (!saved) throw new HTTPException(409, { message: `You already have a ${label} with this mobile number` });
    return c.json({ item: toParty(saved) }, 201);
  });

  ledger.patch(`${path}/:id`, validate(partyPatchSchema), async (c) => {
    const b = c.req.valid("json");
    const phone = b.phone !== undefined ? phoneOrThrow(c, b.phone) : undefined;
    let row: PartyRow | null;
    try {
      row = await c.env.DB.prepare(
        `UPDATE parties SET
           name = COALESCE(?, name), phone = COALESCE(?, phone),
           address = CASE WHEN ? THEN ? ELSE address END,
           notes = CASE WHEN ? THEN ? ELSE notes END,
           updated_at = ?
         WHERE id = ? AND user_id = ? AND kind = ? AND deleted_at IS NULL RETURNING *`,
      )
        .bind(
          b.name ?? null,
          phone ?? null,
          b.address !== undefined ? 1 : 0,
          b.address ?? null,
          b.notes !== undefined ? 1 : 0,
          b.notes ?? null,
          now(),
          c.req.param("id"),
          c.get("user").id,
          kind,
        )
        .first<PartyRow>();
    } catch (e) {
      uniqueViolation(e, `You already have a ${label} with this mobile number`);
    }
    if (!row) throw new HTTPException(404, { message: `${label[0]!.toUpperCase()}${label.slice(1)} not found` });
    return c.json({ item: toParty(row) });
  });

  ledger.delete(`${path}/:id`, async (c) => {
    // Hidden, never removed: its orders and payments stay in the database.
    const r = await c.env.DB.prepare("UPDATE parties SET deleted_at = ? WHERE id = ? AND user_id = ? AND kind = ? AND deleted_at IS NULL")
      .bind(now(), c.req.param("id"), c.get("user").id, kind)
      .run();
    if (!r.meta.changes) throw new HTTPException(404, { message: `${label[0]!.toUpperCase()}${label.slice(1)} not found` });
    return c.json({ ok: true });
  });
}

mountParties("/customers", "customer");
mountParties("/suppliers", "supplier");

// ======================= Drivers =======================

type DriverRow = {
  id: string;
  name: string;
  phone: string;
  license_no: string | null;
  address: string | null;
  notes: string | null;
  daily_salary_paise: number;
  created_at: number;
  updated_at: number;
  vehicle_count?: number;
};

const driverSchema = z.object({
  name,
  phone: phoneRaw,
  licenseNo: optText(40).transform((v) => (v ? v.toUpperCase() : v)),
  address: optText(300),
  notes: optText(500),
  // Paid once for each day he has at least one order, however many trips.
  dailySalary: z.number().min(0, "Amount can't be negative").max(1_000_000, "Amount is too large").optional(),
});
const driverPatchSchema = driverSchema.partial();

const toDriver = (r: DriverRow) => ({
  id: r.id,
  name: r.name,
  phone: r.phone,
  licenseNo: r.license_no,
  address: r.address,
  notes: r.notes,
  dailySalary: (r.daily_salary_paise ?? 0) / 100,
  vehicleCount: r.vehicle_count ?? 0,
  createdAt: r.created_at,
  updatedAt: r.updated_at,
});

ledger.get("/drivers", async (c) => {
  const s = searchClause(c.req.query("q"), ["d.name", "d.phone", "d.license_no"]);
  const { results } = await c.env.DB.prepare(
    `SELECT d.*, (SELECT COUNT(*) FROM vehicles v WHERE v.driver_id = d.id AND v.deleted_at IS NULL) AS vehicle_count
       FROM drivers d WHERE d.user_id = ? AND d.deleted_at IS NULL${s.sql} ORDER BY d.name COLLATE NOCASE LIMIT ${MAX_LIST}`,
  )
    .bind(c.get("user").id, ...s.args)
    .all<DriverRow>();
  return c.json({ items: results.map(toDriver) });
});

ledger.post("/drivers", validate(driverSchema), async (c) => {
  const b = c.req.valid("json");
  const row: DriverRow = {
    id: crypto.randomUUID(),
    name: b.name,
    phone: phoneOrThrow(c, b.phone),
    license_no: b.licenseNo,
    address: b.address,
    notes: b.notes,
    daily_salary_paise: Math.round((b.dailySalary ?? 0) * 100),
    created_at: now(),
    updated_at: now(),
  };
  // Adding back a hidden driver (same mobile number) brings him back with his history.
  const saved = await c.env.DB.prepare(
    `INSERT INTO drivers (id, user_id, name, phone, license_no, address, notes, daily_salary_paise, created_at, updated_at)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT (user_id, phone) DO UPDATE SET
       name = excluded.name, license_no = excluded.license_no, address = excluded.address, notes = excluded.notes,
       daily_salary_paise = excluded.daily_salary_paise, updated_at = excluded.updated_at, deleted_at = NULL
     WHERE drivers.deleted_at IS NOT NULL
     RETURNING *`,
  )
    .bind(
      row.id, c.get("user").id, row.name, row.phone, row.license_no, row.address, row.notes, row.daily_salary_paise,
      row.created_at, row.updated_at,
    )
    .first<DriverRow>();
  if (!saved) throw new HTTPException(409, { message: "You already have a driver with this mobile number" });
  return c.json({ item: toDriver(saved) }, 201);
});

ledger.patch("/drivers/:id", validate(driverPatchSchema), async (c) => {
  const b = c.req.valid("json");
  const phone = b.phone !== undefined ? phoneOrThrow(c, b.phone) : undefined;
  let row: DriverRow | null;
  try {
    row = await c.env.DB.prepare(
      `UPDATE drivers SET
         name = COALESCE(?, name), phone = COALESCE(?, phone),
         license_no = CASE WHEN ? THEN ? ELSE license_no END,
         address = CASE WHEN ? THEN ? ELSE address END,
         notes = CASE WHEN ? THEN ? ELSE notes END,
         daily_salary_paise = COALESCE(?, daily_salary_paise),
         updated_at = ?
       WHERE id = ? AND user_id = ? AND deleted_at IS NULL RETURNING *`,
    )
      .bind(
        b.name ?? null,
        phone ?? null,
        b.licenseNo !== undefined ? 1 : 0,
        b.licenseNo ?? null,
        b.address !== undefined ? 1 : 0,
        b.address ?? null,
        b.notes !== undefined ? 1 : 0,
        b.notes ?? null,
        b.dailySalary !== undefined ? Math.round(b.dailySalary * 100) : null,
        now(),
        c.req.param("id"),
        c.get("user").id,
      )
      .first<DriverRow>();
  } catch (e) {
    uniqueViolation(e, "You already have a driver with this mobile number");
  }
  if (!row) throw new HTTPException(404, { message: "Driver not found" });
  if (b.dailySalary) {
    // Working days that have no day salary yet get one at this rate. Days of older orders that
    // already carry a per-order salary are skipped, so nothing is paid twice.
    await c.env.DB.prepare(
      `INSERT OR IGNORE INTO driver_days (user_id, driver_id, day, salary_paise)
       SELECT ?1, ?2, order_date, ?3 FROM orders
        WHERE user_id = ?1 AND driver_id = ?2 AND status != 'cancelled' AND deleted_at IS NULL
        GROUP BY order_date HAVING MAX(driver_salary_paise) = 0`,
    )
      .bind(c.get("user").id, row.id, row.daily_salary_paise)
      .run();
  }
  return c.json({ item: toDriver(row) });
});

ledger.delete("/drivers/:id", async (c) => {
  // Hidden, never removed. His vehicles become unassigned so they can get a new driver.
  const uid = c.get("user").id;
  const [r] = await c.env.DB.batch([
    c.env.DB.prepare("UPDATE drivers SET deleted_at = ? WHERE id = ? AND user_id = ? AND deleted_at IS NULL").bind(now(), c.req.param("id"), uid),
    c.env.DB.prepare(
      "UPDATE vehicles SET driver_id = NULL WHERE driver_id = ? AND user_id = ? AND EXISTS (SELECT 1 FROM drivers WHERE id = ? AND deleted_at IS NOT NULL)",
    ).bind(c.req.param("id"), uid, c.req.param("id")),
  ]);
  if (!r?.meta.changes) throw new HTTPException(404, { message: "Driver not found" });
  return c.json({ ok: true });
});

// ======================= Vehicles =======================

type VehicleRow = {
  id: string;
  number: string;
  type: string | null;
  capacity: string | null;
  driver_id: string | null;
  driver_name?: string | null;
  driver_phone?: string | null;
  notes: string | null;
  created_at: number;
  updated_at: number;
};

// "tn01ab1234" / "TN-01-AB-1234" -> "TN 01 AB 1234" (Indian format); other formats are just upper-cased.
export function normalizeVehicleNumber(raw: string) {
  const compact = raw.toUpperCase().replace(/[^A-Z0-9]/g, "");
  const m = compact.match(/^([A-Z]{2})(\d{1,2})([A-Z]{0,3})(\d{1,4})$/);
  if (m) return [m[1], m[2]!.padStart(2, "0"), m[3], m[4]!.padStart(4, "0")].filter(Boolean).join(" ");
  // Bharat series, e.g. 22BH1234AA
  const bh = compact.match(/^(\d{2})(BH)(\d{4})([A-Z]{1,2})$/);
  if (bh) return `${bh[1]} BH ${bh[3]} ${bh[4]}`;
  return raw.trim().toUpperCase().replace(/\s+/g, " ");
}

const vehicleSchema = z.object({
  number: z.string().trim().min(2, "Vehicle number is required").max(20, "Vehicle number is too long"),
  type: optText(40),
  capacity: optText(40),
  driverId: z.string().uuid().optional().nullable(),
  notes: optText(500),
});
const vehiclePatchSchema = vehicleSchema.partial();

const toVehicle = (r: VehicleRow) => ({
  id: r.id,
  number: r.number,
  type: r.type,
  capacity: r.capacity,
  driver: r.driver_id ? { id: r.driver_id, name: r.driver_name ?? null, phone: r.driver_phone ?? null } : null,
  notes: r.notes,
  createdAt: r.created_at,
  updatedAt: r.updated_at,
});

const VEHICLE_SELECT = `SELECT v.*, d.name AS driver_name, d.phone AS driver_phone
  FROM vehicles v LEFT JOIN drivers d ON d.id = v.driver_id`;

async function assertOwnDriver(c: Context<AppEnv>, driverId: string | null | undefined) {
  if (!driverId) return;
  const d = await c.env.DB.prepare("SELECT 1 FROM drivers WHERE id = ? AND user_id = ? AND deleted_at IS NULL").bind(driverId, c.get("user").id).first();
  if (!d) throw new HTTPException(400, { message: "Selected driver not found" });
}

async function getVehicle(c: Context<AppEnv>, id: string) {
  return c.env.DB.prepare(`${VEHICLE_SELECT} WHERE v.id = ? AND v.user_id = ?`).bind(id, c.get("user").id).first<VehicleRow>();
}

ledger.get("/vehicles", async (c) => {
  const s = searchClause(c.req.query("q"), ["v.number", "v.type", "d.name"]);
  const { results } = await c.env.DB.prepare(
    `${VEHICLE_SELECT} WHERE v.user_id = ? AND v.deleted_at IS NULL${s.sql} ORDER BY v.number LIMIT ${MAX_LIST}`,
  )
    .bind(c.get("user").id, ...s.args)
    .all<VehicleRow>();
  return c.json({ items: results.map(toVehicle) });
});

ledger.post("/vehicles", validate(vehicleSchema), async (c) => {
  const b = c.req.valid("json");
  await assertOwnDriver(c, b.driverId);
  // Adding back a hidden vehicle (same number) brings it back with its history.
  const saved = await c.env.DB.prepare(
    `INSERT INTO vehicles (id, user_id, number, type, capacity, driver_id, notes, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT (user_id, number) DO UPDATE SET
       type = excluded.type, capacity = excluded.capacity, driver_id = excluded.driver_id, notes = excluded.notes,
       updated_at = excluded.updated_at, deleted_at = NULL
     WHERE vehicles.deleted_at IS NOT NULL
     RETURNING id`,
  )
    .bind(crypto.randomUUID(), c.get("user").id, normalizeVehicleNumber(b.number), b.type, b.capacity, b.driverId ?? null, b.notes, now(), now())
    .first<{ id: string }>();
  if (!saved) throw new HTTPException(409, { message: "You already have a vehicle with this number" });
  return c.json({ item: toVehicle((await getVehicle(c, saved.id))!) }, 201);
});

ledger.patch("/vehicles/:id", validate(vehiclePatchSchema), async (c) => {
  const b = c.req.valid("json");
  await assertOwnDriver(c, b.driverId);
  let changed;
  try {
    changed = await c.env.DB.prepare(
      `UPDATE vehicles SET
         number = COALESCE(?, number),
         type = CASE WHEN ? THEN ? ELSE type END,
         capacity = CASE WHEN ? THEN ? ELSE capacity END,
         driver_id = CASE WHEN ? THEN ? ELSE driver_id END,
         notes = CASE WHEN ? THEN ? ELSE notes END,
         updated_at = ?
       WHERE id = ? AND user_id = ? AND deleted_at IS NULL`,
    )
      .bind(
        b.number !== undefined ? normalizeVehicleNumber(b.number) : null,
        b.type !== undefined ? 1 : 0,
        b.type ?? null,
        b.capacity !== undefined ? 1 : 0,
        b.capacity ?? null,
        b.driverId !== undefined ? 1 : 0,
        b.driverId ?? null,
        b.notes !== undefined ? 1 : 0,
        b.notes ?? null,
        now(),
        c.req.param("id"),
        c.get("user").id,
      )
      .run();
  } catch (e) {
    uniqueViolation(e, "You already have a vehicle with this number");
  }
  if (!changed.meta.changes) throw new HTTPException(404, { message: "Vehicle not found" });
  return c.json({ item: toVehicle((await getVehicle(c, c.req.param("id")))!) });
});

ledger.delete("/vehicles/:id", async (c) => {
  // Hidden, never removed: its orders and fuel entries stay.
  const r = await c.env.DB.prepare("UPDATE vehicles SET deleted_at = ? WHERE id = ? AND user_id = ? AND deleted_at IS NULL")
    .bind(now(), c.req.param("id"), c.get("user").id)
    .run();
  if (!r.meta.changes) throw new HTTPException(404, { message: "Vehicle not found" });
  return c.json({ ok: true });
});

// ======================= Warehouses (drop points) & petrol bunks =======================
// Same fields (name, optional phone, address, notes), each in its own table.

type PlaceRow = {
  id: string;
  name: string;
  phone: string | null;
  address: string | null;
  notes: string | null;
  created_at: number;
  updated_at: number;
};

const placeSchema = z.object({
  name,
  // Phone is optional here.
  phone: z.string().trim().max(24).optional().nullable().transform((v) => (v ? v : null)),
  address: optText(300),
  notes: optText(500),
});
const placePatchSchema = placeSchema.partial();

const toPlace = (r: PlaceRow) => ({
  id: r.id,
  name: r.name,
  phone: r.phone,
  address: r.address,
  notes: r.notes,
  createdAt: r.created_at,
  updatedAt: r.updated_at,
});

function mountPlaces(path: string, table: "warehouses" | "bunks", label: string) {
  const Label = `${label[0]!.toUpperCase()}${label.slice(1)}`;
  const dup = `You already have a ${label} with this name`;

  ledger.get(path, async (c) => {
    const s = searchClause(c.req.query("q"), ["name", "address", "COALESCE(phone, '')"]);
    const { results } = await c.env.DB.prepare(
      `SELECT * FROM ${table} WHERE user_id = ? AND deleted_at IS NULL${s.sql} ORDER BY name COLLATE NOCASE LIMIT ${MAX_LIST}`,
    )
      .bind(c.get("user").id, ...s.args)
      .all<PlaceRow>();
    return c.json({ items: results.map(toPlace) });
  });

  ledger.post(path, validate(placeSchema), async (c) => {
    const b = c.req.valid("json");
    const row: PlaceRow = {
      id: crypto.randomUUID(),
      name: b.name,
      phone: b.phone ? phoneOrThrow(c, b.phone) : null,
      address: b.address,
      notes: b.notes,
      created_at: now(),
      updated_at: now(),
    };
    // Adding back a hidden one (same name) brings it back with its history.
    const saved = await c.env.DB.prepare(
      `INSERT INTO ${table} (id, user_id, name, phone, address, notes, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
       ON CONFLICT (user_id, name) DO UPDATE SET
         phone = excluded.phone, address = excluded.address, notes = excluded.notes,
         updated_at = excluded.updated_at, deleted_at = NULL
       WHERE ${table}.deleted_at IS NOT NULL
       RETURNING *`,
    )
      .bind(row.id, c.get("user").id, row.name, row.phone, row.address, row.notes, row.created_at, row.updated_at)
      .first<PlaceRow>();
    if (!saved) throw new HTTPException(409, { message: dup });
    return c.json({ item: toPlace(saved) }, 201);
  });

  ledger.patch(`${path}/:id`, validate(placePatchSchema), async (c) => {
    const b = c.req.valid("json");
    const phone = b.phone ? phoneOrThrow(c, b.phone) : b.phone;
    let row: PlaceRow | null;
    try {
      row = await c.env.DB.prepare(
        `UPDATE ${table} SET
           name = COALESCE(?, name),
           phone = CASE WHEN ? THEN ? ELSE phone END,
           address = CASE WHEN ? THEN ? ELSE address END,
           notes = CASE WHEN ? THEN ? ELSE notes END,
           updated_at = ?
         WHERE id = ? AND user_id = ? AND deleted_at IS NULL RETURNING *`,
      )
        .bind(
          b.name ?? null,
          phone !== undefined ? 1 : 0,
          phone ?? null,
          b.address !== undefined ? 1 : 0,
          b.address ?? null,
          b.notes !== undefined ? 1 : 0,
          b.notes ?? null,
          now(),
          c.req.param("id"),
          c.get("user").id,
        )
        .first<PlaceRow>();
    } catch (e) {
      uniqueViolation(e, dup);
    }
    if (!row) throw new HTTPException(404, { message: `${Label} not found` });
    return c.json({ item: toPlace(row) });
  });

  ledger.delete(`${path}/:id`, async (c) => {
    // Hidden, never removed: orders / fuel entries keep their link and name.
    const r = await c.env.DB.prepare(`UPDATE ${table} SET deleted_at = ? WHERE id = ? AND user_id = ? AND deleted_at IS NULL`)
      .bind(now(), c.req.param("id"), c.get("user").id)
      .run();
    if (!r.meta.changes) throw new HTTPException(404, { message: `${Label} not found` });
    return c.json({ ok: true });
  });
}

mountPlaces("/warehouses", "warehouses", "warehouse");
mountPlaces("/bunks", "bunks", "petrol bunk");

// ======================= Dashboard summary =======================

ledger.get("/summary", async (c) => {
  const uid = c.get("user").id;
  // The app sends its local date so "today" and "this month" match the user's day.
  const todayRaw = c.req.query("today");
  const today = todayRaw && /^\d{4}-\d{2}-\d{2}$/.test(todayRaw) ? todayRaw : new Date().toISOString().slice(0, 10);
  const monthStart = `${today.slice(0, 8)}01`;
  const row = await c.env.DB.prepare(
    `SELECT
       (SELECT COUNT(*) FROM parties  WHERE user_id = ?1 AND kind = 'customer' AND deleted_at IS NULL) AS customers,
       (SELECT COUNT(*) FROM parties  WHERE user_id = ?1 AND kind = 'supplier' AND deleted_at IS NULL) AS suppliers,
       (SELECT COUNT(*) FROM drivers  WHERE user_id = ?1 AND deleted_at IS NULL)                       AS drivers,
       (SELECT COUNT(*) FROM vehicles WHERE user_id = ?1 AND deleted_at IS NULL)                       AS vehicles,
       (SELECT COUNT(*) FROM warehouses WHERE user_id = ?1 AND deleted_at IS NULL)                     AS warehouses,
       (SELECT COUNT(*) FROM bunks WHERE user_id = ?1 AND deleted_at IS NULL)                          AS bunks,
       (SELECT COUNT(*) FROM vehicles WHERE user_id = ?1 AND deleted_at IS NULL AND driver_id IS NULL) AS unassignedVehicles`,
  )
    .bind(uid)
    .first<Record<string, number>>();
  const [todayPnl, monthPnl, allPnl] = await Promise.all([
    orderTotals(c.env.DB, uid, today, today),
    orderTotals(c.env.DB, uid, monthStart, today),
    orderTotals(c.env.DB, uid),
  ]);
  c.header("Cache-Control", "private, no-store");
  return c.json({ summary: row, pnl: { today: todayPnl, month: monthPnl, all: allPnl }, today });
});
