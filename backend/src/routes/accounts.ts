import { Hono } from "hono";
import type { Context } from "hono";
import { HTTPException } from "hono/http-exception";
import { z } from "zod";
import { validate } from "../lib/validate";
import type { AppEnv } from "../types";

/**
 * Party accounts: payments + credit/debit statements for customers, suppliers and drivers.
 * Mounted under /api/ledger (requireAuth applies; everything is scoped to the user).
 *
 * Conventions (amounts in paise internally, rupees in the API):
 *   customer: DEBIT  = order bill (they owe us)      CREDIT = payment received   balance = Dr − Cr  ("to receive")
 *   supplier: CREDIT = yarn value, two-way orders     DEBIT  = payment made       balance = Cr − Dr  ("to pay")
 *   driver:   CREDIT = day salary + loading           DEBIT  = payment / advance  balance = Cr − Dr  ("to pay")
 *   bunk:     CREDIT = fuel filled on credit          DEBIT  = payment made       balance = Cr − Dr  ("to pay")
 * A customer's lines are per drop (one order can deliver to several parties). Cancelled orders are ignored.
 */
export const accounts = new Hono<AppEnv>();

type Kind = "customer" | "supplier" | "driver" | "bunk";
const KINDS = ["customer", "supplier", "driver", "bunk"] as const;
const METHODS = ["cash", "upi", "bank", "cheque", "other"] as const;

const now = () => Math.floor(Date.now() / 1000);
const rupees = (p: number | null | undefined) => (p ?? 0) / 100;
const isoDate = z
  .string()
  .regex(/^\d{4}-\d{2}-\d{2}$/, "Date must be YYYY-MM-DD")
  .refine((s) => new Date(`${s}T00:00:00Z`).toISOString().startsWith(s), "Invalid date");

async function findParty(c: Context<AppEnv>, kind: Kind, id: string) {
  const uid = c.get("user").id;
  type Row = { id: string; name: string; phone: string | null };
  const db = c.env.DB;
  const row =
    kind === "driver"
      ? await db.prepare("SELECT id, name, phone FROM drivers WHERE id = ? AND user_id = ? AND deleted_at IS NULL").bind(id, uid).first<Row>()
      : kind === "bunk"
        ? await db.prepare("SELECT id, name, phone FROM bunks WHERE id = ? AND user_id = ? AND deleted_at IS NULL").bind(id, uid).first<Row>()
        : await db.prepare("SELECT id, name, phone FROM parties WHERE id = ? AND user_id = ? AND kind = ? AND deleted_at IS NULL").bind(id, uid, kind).first<Row>();
  const shown = { customer: "Party", supplier: "Mill", driver: "Driver", bunk: "Petrol bunk" }[kind];
  if (!row) throw new HTTPException(404, { message: `${shown} not found` });
  return row;
}

// ---------------- Statement ----------------

type Entry = {
  id: string;
  type: "order" | "commission" | "payment" | "salary" | "fuel";
  date: string;
  createdAt: number;
  ref: string; // "#12" or payment method
  description: string;
  debit: number; // paise
  credit: number; // paise
  orderId?: string;
  // Structured details so the app can show the line in any language.
  meta?: {
    other: string; weightKg: number; vehicle: string; mode: string;
    dropArea: string | null; bundles: number | null; kgPerBundle: number | null;
    salary: number; loading: number; tax: number; warehouse: string | null; billNo: string | null; challanNo: string | null;
    // For the bill shared on WhatsApp.
    transport: number; yarnValue: number; taxRate: number;
  } | Record<string, unknown>;
  payment?: { id: string; method: string; note: string | null; amount: number; side: string; entryType: string };
};

/** All ledger entries for one party, oldest first. */
async function entriesFor(c: Context<AppEnv>, kind: Kind, id: string): Promise<Entry[]> {
  const uid = c.get("user").id;
  const db = c.env.DB;

  // Orders → the side that depends on who the party is.
  const orderSql = {
    // One line per drop: an order delivering to two parties bills each for their own part.
    customer: `SELECT d.id AS entry_id, o.id, o.order_no, o.order_date, o.created_at, o.supplier_name AS other, o.vehicle_number,
                      d.weight_kg AS yarn_weight_kg, o.mode, d.drop_area, d.bundles, d.kg_per_bundle, o.driver_salary_paise,
                      o.loading_paise, CASE WHEN o.mode = 'two_way' THEN d.tax_paise ELSE 0 END AS tax_paise, d.warehouse_name,
                      d.bill_no, d.challan_no, d.transport_paise, d.yarn_cost_paise + d.yarn_profit_paise AS yarn_value_paise, o.tax_rate,
                      d.bill_paise + CASE WHEN o.mode = 'two_way' THEN d.tax_paise ELSE 0 END AS amount
                 FROM order_drops d JOIN orders o ON o.id = d.order_id
               WHERE d.user_id = ? AND d.customer_id = ? AND o.status != 'cancelled' AND o.deleted_at IS NULL`,
    supplier: `SELECT id AS entry_id, id, order_no, order_date, created_at, customer_name AS other, vehicle_number, yarn_weight_kg, mode,
                      drop_area, bundles, kg_per_bundle, driver_salary_paise, loading_paise, 0 AS tax_paise, warehouse_name, bill_no, transport_paise, yarn_cost_paise + yarn_profit_paise AS yarn_value_paise, tax_rate,
                      yarn_cost_paise AS amount FROM orders
               WHERE user_id = ? AND supplier_id = ? AND status != 'cancelled' AND deleted_at IS NULL AND mode = 'two_way' AND yarn_cost_paise > 0`,
    driver: `SELECT id AS entry_id, id, order_no, order_date, created_at, (supplier_name || ' → ' || customer_name) AS other, vehicle_number,
                    yarn_weight_kg, mode, drop_area, bundles, kg_per_bundle, driver_salary_paise, loading_paise,
                    0 AS tax_paise, warehouse_name, bill_no, transport_paise, yarn_cost_paise + yarn_profit_paise AS yarn_value_paise, tax_rate,
                    driver_salary_paise + loading_paise AS amount FROM orders
             WHERE user_id = ? AND driver_id = ? AND status != 'cancelled' AND deleted_at IS NULL AND driver_salary_paise + loading_paise > 0`,
    // Bunks have no order lines (fuel is entered separately).
    bunk: `SELECT id AS entry_id, * FROM orders WHERE user_id = ? AND id = ? AND 0`,
  }[kind];

  const [orders, pays, comms, days, fuel] = await db.batch([
    db.prepare(orderSql).bind(uid, id),
    db.prepare(
      "SELECT * FROM payments WHERE user_id = ? AND party_kind = ? AND party_id = ? AND deleted_at IS NULL",
    ).bind(uid, kind, id),
    // Commission received from the supplier (only suppliers have these lines).
    db.prepare(
      `SELECT id, order_no, order_date, created_at, customer_name AS other, vehicle_number, yarn_weight_kg, mode,
              drop_area, bundles, kg_per_bundle, driver_salary_paise, loading_paise, 0 AS tax_paise, warehouse_name, bill_no, transport_paise, yarn_cost_paise + yarn_profit_paise AS yarn_value_paise, tax_rate,
              commission_paise AS amount FROM orders
        WHERE user_id = ? AND supplier_id = ? AND ? = 'supplier' AND status != 'cancelled' AND deleted_at IS NULL
          AND commission_type = 'earned' AND commission_paise > 0`,
    ).bind(uid, id, kind),
    // Driver: one day's salary per working day, with how many trips that day.
    db.prepare(
      `SELECT dd.day, dd.salary_paise,
              (SELECT COUNT(*) FROM orders o WHERE o.user_id = dd.user_id AND o.driver_id = dd.driver_id
                  AND o.order_date = dd.day AND o.status != 'cancelled' AND o.deleted_at IS NULL) AS trips
         FROM driver_days dd WHERE dd.user_id = ? AND dd.driver_id = ? AND ? = 'driver'`,
    ).bind(uid, id, kind),
    // Bunk: fuel filled on credit.
    db.prepare(
      `SELECT f.*, COALESCE(v.number, f.vehicle_number) AS vehicle_number
         FROM fuel_entries f LEFT JOIN vehicles v ON v.id = f.vehicle_id
        WHERE f.user_id = ? AND f.bunk_id = ? AND ? = 'bunk' AND f.deleted_at IS NULL`,
    ).bind(uid, id, kind),
  ]);

  type O = {
    entry_id: string;
    id: string; order_no: number; order_date: string; created_at: number; other: string; vehicle_number: string;
    yarn_weight_kg: number; mode: string; amount: number; drop_area: string | null; bundles: number | null;
    kg_per_bundle: number | null; driver_salary_paise: number; loading_paise: number;
    tax_paise: number; warehouse_name: string | null; bill_no: string | null; challan_no?: string | null;
    transport_paise: number; yarn_value_paise: number; tax_rate: number;
  };
  type P = {
    id: string; payment_date: string; created_at: number; amount_paise: number; method: string; note: string | null;
    side: "debit" | "credit"; entry_type: "payment" | "adjustment";
  };

  const entries: Entry[] = [];
  for (const o of (orders?.results ?? []) as O[]) {
    const desc =
      kind === "customer"
        ? `Order · ${o.other} · ${o.yarn_weight_kg} kg${o.mode === "two_way" ? " (yarn + transport)" : " (transport)"}`
        : kind === "supplier"
          ? `Yarn · ${o.yarn_weight_kg} kg → ${o.other}`
          : `Trip salary · ${o.vehicle_number} · ${o.other}`;
    entries.push({
      id: `o:${o.entry_id}`,
      type: "order",
      date: o.order_date,
      createdAt: o.created_at,
      ref: `#${o.order_no}`,
      description: desc,
      debit: kind === "customer" ? o.amount : 0,
      credit: kind === "customer" ? 0 : o.amount,
      orderId: o.id,
      meta: {
        other: o.other, weightKg: o.yarn_weight_kg, vehicle: o.vehicle_number, mode: o.mode,
        dropArea: o.drop_area, bundles: o.bundles, kgPerBundle: o.kg_per_bundle,
        salary: rupees(o.driver_salary_paise), loading: rupees(o.loading_paise),
        tax: rupees(o.tax_paise), warehouse: o.warehouse_name, billNo: o.bill_no, challanNo: o.challan_no ?? null,
        transport: rupees(o.transport_paise), yarnValue: o.mode === "two_way" ? rupees(o.yarn_value_paise) : 0,
        taxRate: o.tax_rate,
      },
    });
  }
  // Supplier: commission they pay us on each order (a debit: they owe us).
  for (const c of (comms?.results ?? []) as O[]) {
    entries.push({
      id: `c:${c.id}`,
      type: "commission",
      date: c.order_date,
      createdAt: c.created_at,
      ref: `#${c.order_no}`,
      description: `Commission · ${c.yarn_weight_kg} kg → ${c.other}`,
      debit: c.amount,
      credit: 0,
      orderId: c.id,
      meta: {
        other: c.other, weightKg: c.yarn_weight_kg, vehicle: c.vehicle_number, mode: c.mode,
        dropArea: c.drop_area, bundles: c.bundles, kgPerBundle: c.kg_per_bundle,
        salary: rupees(c.driver_salary_paise), loading: rupees(c.loading_paise),
        tax: 0, warehouse: c.warehouse_name, billNo: c.bill_no,
        transport: 0, yarnValue: 0, taxRate: 0,
      },
    });
  }
  for (const d of (days?.results ?? []) as { day: string; salary_paise: number; trips: number }[]) {
    entries.push({
      id: `s:${d.day}`,
      type: "salary",
      date: d.day,
      createdAt: 0,
      ref: "salary",
      description: `Day salary · ${d.trips} trip(s)`,
      debit: 0,
      credit: d.salary_paise,
      meta: { trips: d.trips },
    });
  }
  type F = {
    id: string; fill_date: string; created_at: number; vehicle_number: string; litres: number | null;
    amount_paise: number; bill_no: string | null; notes: string | null;
  };
  for (const f of (fuel?.results ?? []) as F[]) {
    entries.push({
      id: `f:${f.id}`,
      type: "fuel",
      date: f.fill_date,
      createdAt: f.created_at,
      ref: f.bill_no ?? "fuel",
      description: `Fuel · ${f.vehicle_number}${f.litres ? ` · ${f.litres} L` : ""}`,
      debit: 0,
      credit: f.amount_paise,
      meta: { fuelId: f.id, vehicle: f.vehicle_number, litres: f.litres, billNo: f.bill_no, note: f.notes },
    });
  }
  for (const p of (pays?.results ?? []) as P[]) {
    entries.push({
      id: `p:${p.id}`,
      type: "payment",
      date: p.payment_date,
      createdAt: p.created_at,
      ref: p.entry_type === "adjustment" ? "adjustment" : p.method,
      description: p.entry_type === "adjustment" ? `${p.side === "debit" ? "Debit" : "Credit"} adjustment` : kind === "customer" ? "Payment received" : "Payment made",
      debit: p.side === "debit" ? p.amount_paise : 0,
      credit: p.side === "credit" ? p.amount_paise : 0,
      payment: { id: p.id, method: p.method, note: p.note, amount: rupees(p.amount_paise), side: p.side, entryType: p.entry_type },
    });
  }
  entries.sort((a, b) => a.date.localeCompare(b.date) || a.createdAt - b.createdAt);
  return entries;
}

/** Signed balance in the party's natural direction (customer: receivable, others: payable). */
const balanceOf = (kind: Kind, debit: number, credit: number) => (kind === "customer" ? debit - credit : credit - debit);

const statementQuery = z.object({ from: isoDate.optional(), to: isoDate.optional() });

accounts.get("/statement/:kind/:id", async (c) => {
  const kind = c.req.param("kind") as Kind;
  if (!KINDS.includes(kind)) throw new HTTPException(400, { message: "Unknown party type" });
  const q = statementQuery.safeParse(c.req.query());
  if (!q.success) throw new HTTPException(400, { message: q.error.issues[0]?.message ?? "Invalid filter" });
  const { from, to } = q.data;

  const party = await findParty(c, kind, c.req.param("id"));
  const all = await entriesFor(c, kind, party.id);

  // Opening balance = everything before the period.
  let openDr = 0;
  let openCr = 0;
  const inRange: Entry[] = [];
  for (const e of all) {
    if (from && e.date < from) {
      openDr += e.debit;
      openCr += e.credit;
    } else if (!to || e.date <= to) {
      inRange.push(e);
    }
  }
  let running = balanceOf(kind, openDr, openCr);
  let periodDr = 0;
  let periodCr = 0;
  const rows = inRange.map((e) => {
    periodDr += e.debit;
    periodCr += e.credit;
    running += balanceOf(kind, e.debit, e.credit);
    return { ...e, debit: rupees(e.debit), credit: rupees(e.credit), balance: rupees(running) };
  });
  const allDr = all.reduce((s, e) => s + e.debit, 0);
  const allCr = all.reduce((s, e) => s + e.credit, 0);

  c.header("Cache-Control", "private, no-store");
  return c.json({
    party: { kind, ...party },
    opening: rupees(balanceOf(kind, openDr, openCr)),
    debit: rupees(periodDr),
    credit: rupees(periodCr),
    closing: rupees(running),
    // Overall balance right now, whatever the filter.
    balance: rupees(balanceOf(kind, allDr, allCr)),
    // Newest first for display.
    entries: rows.reverse(),
  });
});

// ---------------- Balances for the directory lists ----------------

/** Hidden contacts are left out of the balances and totals (their records stay in the database). */
const visible = (table: "parties" | "drivers" | "bunks") =>
  `HAVING id NOT IN (SELECT id FROM ${table} WHERE user_id = ?1 AND deleted_at IS NOT NULL)`;

accounts.get("/balances", async (c) => {
  const uid = c.get("user").id;
  const db = c.env.DB;
  const [cust, sup, drv, bunk] = await db.batch([
    db.prepare(
      `SELECT id, SUM(dr) - SUM(cr) AS bal FROM (
         SELECT d.customer_id AS id, d.bill_paise + CASE WHEN o.mode = 'two_way' THEN d.tax_paise ELSE 0 END AS dr, 0 AS cr
           FROM order_drops d JOIN orders o ON o.id = d.order_id
          WHERE d.user_id = ?1 AND d.customer_id IS NOT NULL AND o.status != 'cancelled' AND o.deleted_at IS NULL
         UNION ALL
         SELECT party_id, CASE WHEN side = 'debit' THEN amount_paise ELSE 0 END, CASE WHEN side = 'credit' THEN amount_paise ELSE 0 END
           FROM payments WHERE user_id = ?1 AND party_kind = 'customer' AND deleted_at IS NULL
       ) GROUP BY id ${visible("parties")}`,
    ).bind(uid),
    db.prepare(
      `SELECT id, SUM(cr) - SUM(dr) AS bal FROM (
         SELECT supplier_id AS id, 0 AS dr, yarn_cost_paise AS cr FROM orders
          WHERE user_id = ?1 AND supplier_id IS NOT NULL AND status != 'cancelled' AND deleted_at IS NULL AND mode = 'two_way'
         UNION ALL
         SELECT supplier_id, commission_paise, 0 FROM orders
          WHERE user_id = ?1 AND supplier_id IS NOT NULL AND status != 'cancelled' AND deleted_at IS NULL
            AND commission_type = 'earned' AND commission_paise > 0
         UNION ALL
         SELECT party_id, CASE WHEN side = 'debit' THEN amount_paise ELSE 0 END, CASE WHEN side = 'credit' THEN amount_paise ELSE 0 END
           FROM payments WHERE user_id = ?1 AND party_kind = 'supplier' AND deleted_at IS NULL
       ) GROUP BY id ${visible("parties")}`,
    ).bind(uid),
    db.prepare(
      `SELECT id, SUM(cr) - SUM(dr) AS bal FROM (
         SELECT driver_id AS id, 0 AS dr, driver_salary_paise + loading_paise AS cr FROM orders
          WHERE user_id = ?1 AND driver_id IS NOT NULL AND status != 'cancelled' AND deleted_at IS NULL
         UNION ALL
         SELECT driver_id, 0, salary_paise FROM driver_days WHERE user_id = ?1
         UNION ALL
         SELECT party_id, CASE WHEN side = 'debit' THEN amount_paise ELSE 0 END, CASE WHEN side = 'credit' THEN amount_paise ELSE 0 END
           FROM payments WHERE user_id = ?1 AND party_kind = 'driver' AND deleted_at IS NULL
       ) GROUP BY id ${visible("drivers")}`,
    ).bind(uid),
    db.prepare(
      `SELECT id, SUM(cr) - SUM(dr) AS bal FROM (
         SELECT bunk_id AS id, 0 AS dr, amount_paise AS cr FROM fuel_entries WHERE user_id = ?1 AND bunk_id IS NOT NULL AND deleted_at IS NULL
         UNION ALL
         SELECT party_id, CASE WHEN side = 'debit' THEN amount_paise ELSE 0 END, CASE WHEN side = 'credit' THEN amount_paise ELSE 0 END
           FROM payments WHERE user_id = ?1 AND party_kind = 'bunk' AND deleted_at IS NULL
       ) GROUP BY id ${visible("bunks")}`,
    ).bind(uid),
  ]);
  const toMap = (r: D1Result<unknown> | undefined) =>
    Object.fromEntries(((r?.results ?? []) as { id: string; bal: number }[]).map((x) => [x.id, rupees(x.bal)]));
  const customer = toMap(cust);
  const supplier = toMap(sup);
  const driver = toMap(drv);
  const bunks = toMap(bunk);
  const sum = (m: Record<string, number>) => Math.round(Object.values(m).reduce((a, b) => a + b, 0) * 100) / 100;
  c.header("Cache-Control", "private, no-store");
  return c.json({
    customer,
    supplier,
    driver,
    bunk: bunks,
    totals: {
      toPayBunks: sum(bunks),
      toReceive: sum(customer),
      toPaySuppliers: sum(supplier),
      toPayDrivers: sum(driver),
      // Suppliers who owe you (e.g. commission), shown separately from what you owe suppliers.
      toReceiveSuppliers: sum(Object.fromEntries(Object.entries(supplier).filter(([, v]) => v < 0).map(([k, v]) => [k, -v]))),
    },
  });
});

// ---------------- Payments ----------------

const paymentSchema = z.object({
  partyKind: z.enum(KINDS),
  partyId: z.string().min(1, "Choose a party").max(64),
  paymentDate: isoDate,
  amount: z.number({ message: "Enter the amount" }).positive("Amount must be more than 0").max(100_000_000),
  method: z.enum(METHODS).default("cash"),
  note: z.string().trim().max(300).optional().nullable().transform((v) => (v ? v : null)),
  // Debit/Credit buttons send these; older app versions omit them (payment on the natural side).
  side: z.enum(["debit", "credit"]).optional(),
  entryType: z.enum(["payment", "adjustment"]).default("payment"),
});

const naturalSide = (kind: Kind) => (kind === "customer" ? "credit" : "debit");

const toPayment = (r: Record<string, unknown>) => ({
  id: r.id,
  partyKind: r.party_kind,
  partyId: r.party_id,
  partyName: r.party_name,
  paymentDate: r.payment_date,
  amount: rupees(r.amount_paise as number),
  method: r.method,
  note: r.note,
  side: r.side,
  entryType: r.entry_type,
  createdAt: r.created_at,
});

accounts.post("/payments", validate(paymentSchema), async (c) => {
  const b = c.req.valid("json");
  const party = await findParty(c, b.partyKind, b.partyId);
  const id = crypto.randomUUID();
  await c.env.DB.prepare(
    `INSERT INTO payments (id, user_id, party_kind, party_id, party_name, payment_date, amount_paise, method, note,
                           side, entry_type, created_at, updated_at)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
  )
    .bind(
      id, c.get("user").id, b.partyKind, party.id, party.name, b.paymentDate, Math.round(b.amount * 100), b.method, b.note,
      b.side ?? naturalSide(b.partyKind), b.entryType, now(), now(),
    )
    .run();
  const row = await c.env.DB.prepare("SELECT * FROM payments WHERE id = ?").bind(id).first();
  return c.json({ item: toPayment(row!) }, 201);
});

const paymentUpdateSchema = z.object({
  side: z.enum(["debit", "credit"]).optional(),
  paymentDate: isoDate,
  amount: z.number().positive("Amount must be more than 0").max(100_000_000),
  method: z.enum(METHODS),
  note: z.string().trim().max(300).optional().nullable().transform((v) => (v ? v : null)),
});

accounts.put("/payments/:id", validate(paymentUpdateSchema), async (c) => {
  const b = c.req.valid("json");
  const row = await c.env.DB.prepare(
    `UPDATE payments SET payment_date = ?, amount_paise = ?, method = ?, note = ?, side = COALESCE(?, side), updated_at = ?
      WHERE id = ? AND user_id = ? AND deleted_at IS NULL RETURNING *`,
  )
    .bind(b.paymentDate, Math.round(b.amount * 100), b.method, b.note, b.side ?? null, now(), c.req.param("id"), c.get("user").id)
    .first();
  if (!row) throw new HTTPException(404, { message: "Payment not found" });
  return c.json({ item: toPayment(row) });
});

accounts.delete("/payments/:id", async (c) => {
  // Hidden, never removed: it is left out of the statement and balances.
  const r = await c.env.DB.prepare("UPDATE payments SET deleted_at = ? WHERE id = ? AND user_id = ? AND deleted_at IS NULL")
    .bind(now(), c.req.param("id"), c.get("user").id)
    .run();
  if (!r.meta.changes) throw new HTTPException(404, { message: "Payment not found" });
  return c.json({ ok: true });
});
