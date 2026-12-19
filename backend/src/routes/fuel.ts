import { Hono } from "hono";
import type { Context } from "hono";
import { HTTPException } from "hono/http-exception";
import { z } from "zod";
import { validate } from "../lib/validate";
import type { AppEnv } from "../types";

/**
 * Fuel filled at petrol bunks (daily or weekly, not per order). Each fill is
 * on credit to the bunk (its ledger: To pay) and an expense in profit & loss
 * on the fill date. Mounted under /api/ledger/fuel (requireAuth applies).
 */
export const fuel = new Hono<AppEnv>();

const now = () => Math.floor(Date.now() / 1000);
const rupees = (p: number | null | undefined) => (p ?? 0) / 100;
const isoDate = z
  .string()
  .regex(/^\d{4}-\d{2}-\d{2}$/, "Date must be YYYY-MM-DD")
  .refine((s) => !Number.isNaN(Date.parse(`${s}T00:00:00Z`)) && new Date(`${s}T00:00:00Z`).toISOString().startsWith(s), "Invalid date");
const optText = (max: number) =>
  z.string().trim().max(max).optional().nullable().transform((v) => (v ? v : null));

const fuelSchema = z.object({
  fillDate: isoDate,
  vehicleId: z.string({ message: "Choose a vehicle" }).uuid("Choose a vehicle"),
  bunkId: z.string({ message: "Choose a petrol bunk" }).uuid("Choose a petrol bunk"),
  litres: z.number().positive("Litres must be more than 0").max(100_000).optional().nullable(),
  amount: z.number({ message: "Enter the amount" }).positive("Amount must be more than 0").max(10_000_000, "Amount is too large"),
  billNo: optText(40),
  notes: optText(300),
});
type FuelInput = z.infer<typeof fuelSchema>;

type FuelRow = {
  id: string;
  fill_date: string;
  vehicle_id: string | null;
  vehicle_number: string;
  bunk_id: string | null;
  bunk_name: string;
  litres: number | null;
  amount_paise: number;
  bill_no: string | null;
  notes: string | null;
  created_at: number;
  updated_at: number;
};

// Live names when the vehicle / bunk still exists, snapshot otherwise.
const SELECT = `SELECT f.*, COALESCE(v.number, f.vehicle_number) AS vehicle_number, COALESCE(b.name, f.bunk_name) AS bunk_name
  FROM fuel_entries f
  LEFT JOIN vehicles v ON v.id = f.vehicle_id
  LEFT JOIN bunks b ON b.id = f.bunk_id`;

const toFuel = (r: FuelRow) => ({
  id: r.id,
  fillDate: r.fill_date,
  vehicle: { id: r.vehicle_id, number: r.vehicle_number },
  bunk: { id: r.bunk_id, name: r.bunk_name },
  litres: r.litres,
  amount: rupees(r.amount_paise),
  // ₹ per litre, when litres were entered.
  rate: r.litres ? Math.round((r.amount_paise / r.litres)) / 100 : null,
  billNo: r.bill_no,
  notes: r.notes,
  createdAt: r.created_at,
  updatedAt: r.updated_at,
});

async function resolve(c: Context<AppEnv>, b: FuelInput) {
  const uid = c.get("user").id;
  const db = c.env.DB;
  const [v, k] = await db.batch([
    db.prepare("SELECT number FROM vehicles WHERE id = ? AND user_id = ?").bind(b.vehicleId, uid),
    db.prepare("SELECT name FROM bunks WHERE id = ? AND user_id = ?").bind(b.bunkId, uid),
  ]);
  const vehicle = v?.results?.[0] as { number: string } | undefined;
  const bunk = k?.results?.[0] as { name: string } | undefined;
  if (!vehicle) throw new HTTPException(400, { message: "Selected vehicle not found" });
  if (!bunk) throw new HTTPException(400, { message: "Selected petrol bunk not found" });
  return { vehicle: vehicle.number, bunk: bunk.name };
}

async function getFuel(c: Context<AppEnv>, id: string) {
  const row = await c.env.DB.prepare(`${SELECT} WHERE f.id = ? AND f.user_id = ? AND f.deleted_at IS NULL`).bind(id, c.get("user").id).first<FuelRow>();
  if (!row) throw new HTTPException(404, { message: "Fuel entry not found" });
  return toFuel(row);
}

const listQuery = z.object({
  from: isoDate.optional(),
  to: isoDate.optional(),
  vehicleId: z.string().uuid().optional(),
  bunkId: z.string().uuid().optional(),
});

fuel.get("/", async (c) => {
  const q = listQuery.safeParse(c.req.query());
  if (!q.success) throw new HTTPException(400, { message: q.error.issues[0]?.message ?? "Invalid filter" });
  const { from, to, vehicleId, bunkId } = q.data;
  const where = ["f.user_id = ?", "f.deleted_at IS NULL"];
  const args: string[] = [c.get("user").id];
  if (from) (where.push("f.fill_date >= ?"), args.push(from));
  if (to) (where.push("f.fill_date <= ?"), args.push(to));
  if (vehicleId) (where.push("f.vehicle_id = ?"), args.push(vehicleId));
  if (bunkId) (where.push("f.bunk_id = ?"), args.push(bunkId));
  const { results } = await c.env.DB.prepare(
    `${SELECT} WHERE ${where.join(" AND ")} ORDER BY f.fill_date DESC, f.created_at DESC LIMIT 1000`,
  )
    .bind(...args)
    .all<FuelRow>();
  const items = results.map(toFuel);
  c.header("Cache-Control", "private, no-store");
  return c.json({
    items,
    totals: {
      fills: items.length,
      amount: Math.round(items.reduce((s, f) => s + f.amount * 100, 0)) / 100,
      litres: Math.round(items.reduce((s, f) => s + (f.litres ?? 0), 0) * 100) / 100,
    },
  });
});

fuel.get("/:id", async (c) => c.json({ item: await getFuel(c, c.req.param("id")) }));

fuel.post("/", validate(fuelSchema), async (c) => {
  const b = c.req.valid("json");
  const names = await resolve(c, b);
  const id = crypto.randomUUID();
  await c.env.DB.prepare(
    `INSERT INTO fuel_entries (id, user_id, fill_date, vehicle_id, vehicle_number, bunk_id, bunk_name, litres, amount_paise,
                               bill_no, notes, created_at, updated_at)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
  )
    .bind(
      id, c.get("user").id, b.fillDate, b.vehicleId, names.vehicle, b.bunkId, names.bunk, b.litres ?? null,
      Math.round(b.amount * 100), b.billNo, b.notes, now(), now(),
    )
    .run();
  return c.json({ item: await getFuel(c, id) }, 201);
});

fuel.put("/:id", validate(fuelSchema), async (c) => {
  const b = c.req.valid("json");
  const names = await resolve(c, b);
  const r = await c.env.DB.prepare(
    `UPDATE fuel_entries SET fill_date = ?, vehicle_id = ?, vehicle_number = ?, bunk_id = ?, bunk_name = ?, litres = ?,
       amount_paise = ?, bill_no = ?, notes = ?, updated_at = ?
     WHERE id = ? AND user_id = ? AND deleted_at IS NULL`,
  )
    .bind(
      b.fillDate, b.vehicleId, names.vehicle, b.bunkId, names.bunk, b.litres ?? null, Math.round(b.amount * 100), b.billNo,
      b.notes, now(), c.req.param("id"), c.get("user").id,
    )
    .run();
  if (!r.meta.changes) throw new HTTPException(404, { message: "Fuel entry not found" });
  return c.json({ item: await getFuel(c, c.req.param("id")) });
});

fuel.delete("/:id", async (c) => {
  // Hidden, never removed: it is left out of the bunk account and fuel totals.
  const r = await c.env.DB.prepare("UPDATE fuel_entries SET deleted_at = ? WHERE id = ? AND user_id = ? AND deleted_at IS NULL")
    .bind(now(), c.req.param("id"), c.get("user").id)
    .run();
  if (!r.meta.changes) throw new HTTPException(404, { message: "Fuel entry not found" });
  return c.json({ ok: true });
});
