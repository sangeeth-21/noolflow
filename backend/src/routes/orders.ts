import { Hono } from "hono";
import type { Context } from "hono";
import { HTTPException } from "hono/http-exception";
import { z } from "zod";
import { validate } from "../lib/validate";
import type { AppEnv } from "../types";

/**
 * Orders: one trip from a mill, delivering yarn to one or more parties (drops).
 * Mounted under /api/ledger/orders, so the ledger router's requireAuth applies
 * and every query is scoped to the signed-in user.
 *
 * Profit rules (per order)
 *   one_way : transport − loading − other expenses (− older per-trip salary / diesel)
 *   two_way : the above + yarn weight × fixed profit per kg
 *   ± commission from / to the mill
 * GST is only on yarn, never on transport: two-way it is on our bill; one-way it
 * is on the yarn the party pays the mill (tracked per drop as Pending / Paid).
 * Driver salary is per working day (driver_days) and fuel is entered at petrol
 * bunks (fuel_entries); both are counted in the period totals, not per order.
 * A negative profit is a loss. Cancelled orders are left out of totals.
 */
export const orders = new Hono<AppEnv>();

const now = () => Math.floor(Date.now() / 1000);
const MAX_LIST = 500;
const STATUSES = ["pending", "in_transit", "delivered", "cancelled"] as const;

// ---------- money helpers (rupees in the API, paise in the DB) ----------
const toPaise = (rupees: number) => Math.round(rupees * 100);
const rupees = (paise: number | null | undefined) => (paise ?? 0) / 100;
const money = (max = 100_000_000) =>
  z.number({ message: "Enter an amount" }).min(0, "Amount can't be negative").max(max, "Amount is too large");

const isoDate = z
  .string()
  .regex(/^\d{4}-\d{2}-\d{2}$/, "Date must be YYYY-MM-DD")
  .refine((s) => !Number.isNaN(Date.parse(`${s}T00:00:00Z`)) && new Date(`${s}T00:00:00Z`).toISOString().startsWith(s), "Invalid date");

const optText = (max: number) =>
  z.string().trim().max(max).optional().nullable().transform((v) => (v ? v : null));

// One drop = the part of the yarn delivered to one party.
const dropFields = {
  customerId: z.string().uuid("Choose a party"),
  // bundles × kg per bundle; older app versions send yarnWeightKg directly.
  bundles: z.number().int("Bundles must be a whole number").positive("Enter the number of bundles").max(100_000).optional(),
  kgPerBundle: z.number().positive("Kg per bundle must be more than 0").max(10_000).optional(),
  yarnWeightKg: z.number().positive("Yarn weight must be more than 0").max(1_000_000).optional(),
  dropArea: optText(120),
  warehouseId: z.string().uuid().optional().nullable(), // optional drop point from the warehouse list
  billNo: optText(40),
  // Delivery challan no. Not sent by older app versions: then the saved one is kept.
  challanNo: z.string().trim().max(40, "Challan no. is too long").optional().nullable(),
  // Per bundle (current app): total = bundles × rate. Older app versions send the total.
  transportPerBundle: money(1_000_000).optional(),
  transportCharge: money().optional(),
};
const dropSchema = z.object({
  // An existing drop keeps its yarn payment status. Drops of orders from before v1.5
  // have 32-hex ids (not UUID format), so any id string is accepted here.
  id: z.string().min(1).max(64).optional(),
  ...dropFields,
});
type DropInput = z.infer<typeof dropSchema>;

const orderSchema = z
  .object({
    orderDate: isoDate,
    mode: z.enum(["one_way", "two_way"]),
    status: z.enum(STATUSES).default("pending"),
    supplierId: z.string().uuid("Choose a mill"),
    vehicleId: z.string().uuid("Choose a vehicle"),
    driverId: z.string().uuid("Choose a driver"),
    // Several parties in one trip. Older app versions send one party at the top level instead.
    drops: z.array(dropSchema).min(1, "Add at least one party").max(10, "At most 10 parties in one order").optional(),
    customerId: dropFields.customerId.optional(),
    bundles: dropFields.bundles,
    kgPerBundle: dropFields.kgPerBundle,
    yarnWeightKg: dropFields.yarnWeightKg,
    dropArea: dropFields.dropArea,
    warehouseId: dropFields.warehouseId,
    billNo: dropFields.billNo,
    transportPerBundle: dropFields.transportPerBundle,
    transportCharge: dropFields.transportCharge,
    yarnPricePerKg: money(1_000_000).default(0),
    yarnProfitPerKg: money(1_000_000).default(0),
    loadingPerBundle: money(1_000_000).optional(), // × all bundles of the order, paid to the driver
    commissionPerBundle: money(1_000_000).optional(), // × all bundles, received from the mill
    // Older per-order salary. The app now uses the driver's salary per day (driver_days).
    driverSalary: money().default(0),
    loadingCharge: money().default(0), // paid to the driver
    // GST % on the yarn only, never transport. Two-way: on our bill. One-way: on the yarn the party pays the mill.
    taxPercent: z.number().min(0, "Tax can't be negative").max(100, "Tax can't be more than 100%").default(0),
    // Optional commission per kg: earned adds to profit, paid reduces it.
    commissionPerKg: money(1_000_000).default(0),
    commissionType: z.enum(["earned", "paid"]).default("earned"),
    otherExpenses: money().default(0),
    dieselCharge: money().default(0), // older per-order diesel; fuel is now entered at the bunk (fuel_entries)
    notes: optText(500),
  })
  .transform((o) => {
    const legacy = o.drops === undefined;
    const drops: DropInput[] = o.drops ?? [
      {
        customerId: o.customerId as string, // checked below
        bundles: o.bundles,
        kgPerBundle: o.kgPerBundle,
        yarnWeightKg: o.yarnWeightKg,
        dropArea: o.dropArea,
        warehouseId: o.warehouseId,
        billNo: o.billNo,
        transportPerBundle: o.transportPerBundle,
        transportCharge: o.transportCharge,
      },
    ];
    return { ...o, drops, legacy };
  })
  .superRefine((o, ctx) => {
    o.drops.forEach((d, i) => {
      const path = (f: string) => (o.legacy ? [f] : ["drops", i, f]);
      if (!d.customerId) ctx.addIssue({ code: "custom", path: path("customerId"), message: "Choose a party" });
      const byBundles = d.bundles !== undefined || d.kgPerBundle !== undefined;
      if (byBundles && (d.bundles === undefined || d.kgPerBundle === undefined)) {
        ctx.addIssue({ code: "custom", path: path("bundles"), message: "Enter both the number of bundles and kg per bundle" });
      }
      if (!byBundles && d.yarnWeightKg === undefined) {
        ctx.addIssue({ code: "custom", path: path("bundles"), message: "Enter the number of bundles and kg per bundle" });
      }
      if (d.transportPerBundle !== undefined && d.bundles === undefined) {
        ctx.addIssue({ code: "custom", path: path("bundles"), message: "Enter the number of bundles" });
      }
      if (d.transportPerBundle === undefined && d.transportCharge === undefined) {
        ctx.addIssue({ code: "custom", path: path("transportPerBundle"), message: "Enter the transport charge per bundle" });
      }
    });
    const perBundle = o.loadingPerBundle !== undefined || o.commissionPerBundle !== undefined;
    if (perBundle && o.drops.some((d) => d.bundles === undefined)) {
      ctx.addIssue({ code: "custom", path: ["bundles"], message: "Enter the number of bundles" });
    }
    if (o.mode === "two_way" && o.yarnProfitPerKg <= 0) {
      ctx.addIssue({ code: "custom", path: ["yarnProfitPerKg"], message: "Enter the yarn profit per kg for a two-way order" });
    }
  });
type OrderInput = z.infer<typeof orderSchema>;

const round3 = (n: number) => Math.round(n * 1000) / 1000;

/** One drop's amounts, in paise. */
function dropAmounts(d: DropInput, mode: OrderInput["mode"], pricePaise: number, marginPaise: number, taxPercent: number) {
  const byBundles = d.bundles !== undefined && d.kgPerBundle !== undefined;
  const weight = round3(byBundles ? d.bundles! * d.kgPerBundle! : d.yarnWeightKg!);
  const transportRate = d.transportPerBundle === undefined ? null : toPaise(d.transportPerBundle);
  const transport = transportRate !== null ? (d.bundles ?? 0) * transportRate : toPaise(d.transportCharge ?? 0);
  const twoWay = mode === "two_way";
  const yarnCost = Math.round(weight * pricePaise);
  const yarnProfit = twoWay ? Math.round(weight * marginPaise) : 0;
  return {
    bundles: byBundles ? d.bundles! : null,
    kgPerBundle: byBundles ? round3(d.kgPerBundle!) : null,
    weight,
    transportRate,
    transport,
    yarnCost,
    yarnProfit,
    // One-way: the party only pays us transport (they settle the yarn with the mill).
    // Two-way: we sell the yarn too, at cost + our per-kg profit.
    bill: transport + (twoWay ? yarnCost + yarnProfit : 0),
    // Tax (GST) is on the yarn only, never on transport.
    tax: Math.round(((yarnCost + yarnProfit) * taxPercent) / 100),
  };
}

/** All amounts of an order, in paise. Order totals are the sums of its drops. */
export function amounts(o: OrderInput) {
  const twoWay = o.mode === "two_way";
  const yarnPricePaise = toPaise(o.yarnPricePerKg);
  const yarnMarginPaise = twoWay ? toPaise(o.yarnProfitPerKg) : 0;
  const taxPercent = Math.round(o.taxPercent * 100) / 100;
  const drops = o.drops.map((d) => dropAmounts(d, o.mode, yarnPricePaise, yarnMarginPaise, taxPercent));
  const sum = (f: (d: (typeof drops)[number]) => number) => drops.reduce((s, d) => s + f(d), 0);
  const allBundles = drops.every((d) => d.bundles !== null);
  const bundles = allBundles ? sum((d) => d.bundles!) : null;
  const kgs = new Set(drops.map((d) => d.kgPerBundle));
  const weight = round3(sum((d) => d.weight));
  // bundles × per-bundle rate (rates need bundles; checked in the schema)
  const perBundle = (rate: number | undefined) => (rate === undefined ? null : toPaise(rate));
  const loadingRate = perBundle(o.loadingPerBundle);
  const commissionBundleRate = perBundle(o.commissionPerBundle);
  const times = (rate: number | null) => (rate === null ? null : (bundles ?? 0) * rate);

  const transportPaise = sum((d) => d.transport);
  const driverSalaryPaise = toPaise(o.driverSalary);
  const loadingPaise = times(loadingRate) ?? toPaise(o.loadingCharge);
  const dieselPaise = toPaise(o.dieselCharge);
  const otherExpPaise = toPaise(o.otherExpenses);
  const commissionRatePaise = commissionBundleRate === null ? toPaise(o.commissionPerKg) : 0;
  const commission = times(commissionBundleRate) ?? Math.round(weight * commissionRatePaise);
  // Per-bundle commission is always received from the mill.
  const commissionType = commissionBundleRate === null ? o.commissionType : ("earned" as const);
  const yarnCost = sum((d) => d.yarnCost);
  const yarnProfit = sum((d) => d.yarnProfit);
  const transportProfit = transportPaise - driverSalaryPaise - loadingPaise - dieselPaise - otherExpPaise;
  const signedCommission = commissionType === "paid" ? -commission : commission;
  return {
    drops,
    bundles,
    kgPerBundle: allBundles && kgs.size === 1 ? drops[0]!.kgPerBundle : null,
    yarnWeightKg: weight,
    yarnPricePaise,
    yarnMarginPaise,
    transportPaise,
    driverSalaryPaise,
    loadingPaise,
    dieselPaise,
    otherExpPaise,
    taxPercent,
    // Tax on our bill: two-way only (one-way tax goes on the party's yarn payment to the mill).
    tax: twoWay ? sum((d) => d.tax) : 0,
    commissionRatePaise,
    commissionType,
    commission, // always >= 0; commissionType says which way it goes
    loadingRate,
    commissionBundleRate,
    yarnCost,
    yarnProfit,
    transportProfit,
    profit: transportProfit + yarnProfit + signedCommission,
    customerBill: sum((d) => d.bill), // before tax
  };
}

type OrderRow = {
  id: string;
  order_no: number;
  order_date: string;
  mode: "one_way" | "two_way";
  status: (typeof STATUSES)[number];
  supplier_id: string | null;
  customer_id: string | null;
  vehicle_id: string | null;
  driver_id: string | null;
  supplier_name: string;
  customer_name: string;
  vehicle_number: string;
  driver_name: string;
  yarn_weight_kg: number;
  yarn_price_paise: number;
  yarn_margin_paise: number;
  transport_paise: number;
  driver_salary_paise: number;
  loading_paise: number;
  other_exp_paise: number;
  bundles: number | null;
  kg_per_bundle: number | null;
  drop_area: string | null;
  warehouse_id: string | null;
  warehouse_name: string | null;
  tax_rate: number;
  tax_paise: number;
  commission_rate_paise: number;
  commission_type: "earned" | "paid";
  commission_paise: number;
  bill_no: string | null;
  transport_rate_paise: number | null;
  loading_rate_paise: number | null;
  commission_bundle_paise: number | null;
  diesel_paise: number;
  yarn_paid: number;
  yarn_paid_at: number | null;
  yarn_cost_paise: number;
  yarn_profit_paise: number;
  transport_profit_paise: number;
  profit_paise: number;
  customer_bill_paise: number;
  notes: string | null;
  created_at: number;
  updated_at: number;
};

// Live names when the linked record still exists, snapshot otherwise.
const SELECT = `SELECT o.*,
    COALESCE(s.name, o.supplier_name)  AS supplier_name,
    COALESCE(c.name, o.customer_name)  AS customer_name,
    COALESCE(v.number, o.vehicle_number) AS vehicle_number,
    COALESCE(d.name, o.driver_name)    AS driver_name,
    COALESCE(w.name, o.warehouse_name) AS warehouse_name
  FROM orders o
  LEFT JOIN warehouses w ON w.id = o.warehouse_id
  LEFT JOIN parties  s ON s.id = o.supplier_id
  LEFT JOIN parties  c ON c.id = o.customer_id
  LEFT JOIN vehicles v ON v.id = o.vehicle_id
  LEFT JOIN drivers  d ON d.id = o.driver_id`;

type DropRow = {
  id: string;
  order_id: string;
  seq: number;
  customer_id: string | null;
  customer_name: string;
  bundles: number | null;
  kg_per_bundle: number | null;
  weight_kg: number;
  drop_area: string | null;
  warehouse_id: string | null;
  warehouse_name: string | null;
  bill_no: string | null;
  transport_rate_paise: number | null;
  transport_paise: number;
  yarn_cost_paise: number;
  yarn_profit_paise: number;
  bill_paise: number;
  tax_paise: number;
  yarn_paid: number;
  yarn_paid_at: number | null;
  challan_no: string | null;
  payments?: YarnPaymentRow[];
};

type YarnPaymentRow = {
  id: string; drop_id: string; amount_paise: number; payment_date: string; method: string; note: string | null; created_at: number;
};

const DROP_SELECT = `SELECT d.*,
    COALESCE(c.name, d.customer_name)  AS customer_name,
    COALESCE(w.name, d.warehouse_name) AS warehouse_name
  FROM order_drops d
  LEFT JOIN parties c ON c.id = d.customer_id
  LEFT JOIN warehouses w ON w.id = d.warehouse_id`;

const toDrop = (d: DropRow, mode: OrderRow["mode"]) => {
  const twoWay = mode === "two_way";
  const tax = twoWay ? d.tax_paise : 0; // on our bill
  return {
    id: d.id,
    seq: d.seq,
    customer: { id: d.customer_id, name: d.customer_name },
    bundles: d.bundles,
    kgPerBundle: d.kg_per_bundle,
    weightKg: d.weight_kg,
    dropArea: d.drop_area,
    warehouse: d.warehouse_id || d.warehouse_name ? { id: d.warehouse_id, name: d.warehouse_name } : null,
    billNo: d.bill_no,
    challanNo: d.challan_no,
    transportPerBundle: d.transport_rate_paise === null ? null : rupees(d.transport_rate_paise),
    transportCharge: rupees(d.transport_paise),
    yarnCost: rupees(d.yarn_cost_paise),
    yarnProfit: rupees(d.yarn_profit_paise),
    bill: rupees(d.bill_paise),
    taxAmount: rupees(tax),
    billWithTax: rupees(d.bill_paise + tax),
    // One-way: the yarn (+ GST on it) this party pays the mill directly. Tracked, not in our accounts.
    // Paid in one go or in parts: every part is in `payments` (oldest first).
    yarnPayment: twoWay ? null : yarnPaymentOf([d]),
  };
};

/** Yarn payment summary for one drop or a whole order: due, paid so far, balance and the payment log. */
function yarnPaymentOf(drops: DropRow[]) {
  const due = drops.reduce((s, d) => s + d.yarn_cost_paise + d.tax_paise, 0);
  const payments = drops.flatMap((d) => d.payments ?? []).sort((a, b) => a.payment_date.localeCompare(b.payment_date) || a.created_at - b.created_at);
  const paid = payments.reduce((s, p) => s + p.amount_paise, 0);
  const allPaid = drops.length > 0 && drops.every((d) => d.yarn_paid);
  return {
    amount: rupees(due),
    yarnValue: rupees(drops.reduce((s, d) => s + d.yarn_cost_paise, 0)),
    tax: rupees(drops.reduce((s, d) => s + d.tax_paise, 0)),
    paid: rupees(paid),
    balance: rupees(allPaid ? 0 : Math.max(0, due - paid)),
    // Older app versions only know "paid" / "pending"; "partial" reads as not paid there.
    status: allPaid ? "paid" : paid > 0 ? "partial" : "pending",
    paidAt: allPaid ? Math.max(0, ...drops.map((d) => d.yarn_paid_at ?? 0)) || null : null,
    payments: payments.map((p) => ({
      id: p.id, dropId: p.drop_id, amount: rupees(p.amount_paise), date: p.payment_date, method: p.method, note: p.note, createdAt: p.created_at,
    })),
  };
}

const toOrder = (r: OrderRow, dropRows: DropRow[]) => {
  const drops = dropRows.map((d) => toDrop(d, r.mode));
  const first = drops[0];
  const oneWay = r.mode === "one_way";
  return {
    id: r.id,
    orderNo: r.order_no,
    orderDate: r.order_date,
    mode: r.mode,
    status: r.status,
    supplier: { id: r.supplier_id, name: r.supplier_name },
    // Party / drop / bill no. of the first drop (older app versions show one party).
    customer: first?.customer ?? { id: r.customer_id, name: r.customer_name },
    vehicle: { id: r.vehicle_id, number: r.vehicle_number },
    driver: { id: r.driver_id, name: r.driver_name },
    drops,
    yarnWeightKg: r.yarn_weight_kg,
    bundles: r.bundles,
    kgPerBundle: r.kg_per_bundle,
    dropArea: first ? first.dropArea : r.drop_area,
    loadingCharge: rupees(r.loading_paise),
    yarnPricePerKg: rupees(r.yarn_price_paise),
    yarnProfitPerKg: rupees(r.yarn_margin_paise),
    transportCharge: rupees(r.transport_paise),
    driverSalary: rupees(r.driver_salary_paise),
    otherExpenses: rupees(r.other_exp_paise),
    yarnCost: rupees(r.yarn_cost_paise),
    yarnProfit: rupees(r.yarn_profit_paise),
    transportProfit: rupees(r.transport_profit_paise),
    profit: rupees(r.profit_paise),
    customerBill: rupees(r.customer_bill_paise),
    warehouse: first ? first.warehouse : r.warehouse_id || r.warehouse_name ? { id: r.warehouse_id, name: r.warehouse_name } : null,
    taxPercent: r.tax_rate,
    taxAmount: rupees(r.tax_paise),
    billWithTax: rupees(r.customer_bill_paise + r.tax_paise),
    commissionPerKg: rupees(r.commission_rate_paise),
    commissionType: r.commission_type,
    commission: rupees(r.commission_paise),
    billNo: first ? first.billNo : r.bill_no,
    transportPerBundle: first ? first.transportPerBundle : r.transport_rate_paise === null ? null : rupees(r.transport_rate_paise),
    loadingPerBundle: r.loading_rate_paise === null ? null : rupees(r.loading_rate_paise),
    commissionPerBundle: r.commission_bundle_paise === null ? null : rupees(r.commission_bundle_paise),
    dieselCharge: rupees(r.diesel_paise),
    // One-way: all the yarn (+ GST) the parties pay the mill. "paid" once every drop is paid.
    yarnPayment: oneWay ? yarnPaymentOf(dropRows) : null,
    notes: r.notes,
    createdAt: r.created_at,
    updatedAt: r.updated_at,
  };
};

/** Orders with their drops (one extra query for the whole list). */
async function withDrops(c: Context<AppEnv>, rows: OrderRow[]) {
  if (!rows.length) return [];
  const { results } = await c.env.DB.prepare(
    `${DROP_SELECT} WHERE d.user_id = ? AND d.order_id IN (SELECT value FROM json_each(?)) ORDER BY d.seq`,
  )
    .bind(c.get("user").id, JSON.stringify(rows.map((r) => r.id)))
    .all<DropRow>();
  const oneWay = rows.filter((r) => r.mode === "one_way").map((r) => r.id);
  const pays = oneWay.length
    ? (await c.env.DB.prepare(
        `SELECT id, drop_id, amount_paise, payment_date, method, note, created_at FROM yarn_payments
          WHERE user_id = ? AND deleted_at IS NULL AND order_id IN (SELECT value FROM json_each(?))`,
      ).bind(c.get("user").id, JSON.stringify(oneWay)).all<YarnPaymentRow>()).results
    : [];
  const byDrop = new Map<string, YarnPaymentRow[]>();
  for (const p of pays) byDrop.set(p.drop_id, [...(byDrop.get(p.drop_id) ?? []), p]);
  const byOrder = new Map<string, DropRow[]>();
  for (const d of results) {
    d.payments = byDrop.get(d.id) ?? [];
    byOrder.set(d.order_id, [...(byOrder.get(d.order_id) ?? []), d]);
  }
  return rows.map((r) => toOrder(r, byOrder.get(r.id) ?? []));
}

/** Check every linked record belongs to this user (and is the right kind); return names to snapshot. */
async function resolveLinks(c: Context<AppEnv>, o: OrderInput) {
  const uid = c.get("user").id;
  const db = c.env.DB;
  const results = await db.batch([
    db.prepare("SELECT name FROM parties WHERE id = ? AND user_id = ? AND kind = 'supplier'").bind(o.supplierId, uid),
    db.prepare("SELECT number FROM vehicles WHERE id = ? AND user_id = ?").bind(o.vehicleId, uid),
    db.prepare("SELECT name FROM drivers WHERE id = ? AND user_id = ?").bind(o.driverId, uid),
    ...o.drops.flatMap((d) => [
      db.prepare("SELECT name FROM parties WHERE id = ? AND user_id = ? AND kind = 'customer'").bind(d.customerId, uid),
      db.prepare("SELECT name FROM warehouses WHERE id = ? AND user_id = ?").bind(d.warehouseId ?? "", uid),
    ]),
  ]);
  const first = <T>(r: D1Result<unknown> | undefined) => (r?.results?.[0] as T | undefined) ?? null;
  const supplier = first<{ name: string }>(results[0]);
  const vehicle = first<{ number: string }>(results[1]);
  const driver = first<{ name: string }>(results[2]);
  if (!supplier) throw new HTTPException(400, { message: "Selected mill not found" });
  const drops = o.drops.map((d, i) => {
    const customer = first<{ name: string }>(results[3 + i * 2]);
    const warehouse = first<{ name: string }>(results[4 + i * 2]);
    if (!customer) throw new HTTPException(400, { message: "Selected party not found" });
    if (d.warehouseId && !warehouse) throw new HTTPException(400, { message: "Selected warehouse not found" });
    return { customer: customer.name, warehouse: warehouse?.name ?? null };
  });
  if (!vehicle) throw new HTTPException(400, { message: "Selected vehicle not found" });
  if (!driver) throw new HTTPException(400, { message: "Selected driver not found" });
  return { supplier: supplier.name, vehicle: vehicle.number, driver: driver.name, drops };
}

type Names = Awaited<ReturnType<typeof resolveLinks>>;
type Amounts = ReturnType<typeof amounts>;

/** Insert statements for an order's drops. [keep] carries yarn payment status over on edit. */
function dropInserts(
  c: Context<AppEnv>,
  orderId: string,
  o: OrderInput,
  a: Amounts,
  names: Names,
  keep: (d: DropInput, i: number) => { id: string; yarn_paid: number; yarn_paid_at: number | null; challan_no: string | null } | undefined,
) {
  const uid = c.get("user").id;
  return o.drops.map((d, i) => {
    const x = a.drops[i]!;
    const k = keep(d, i);
    return c.env.DB.prepare(
      `INSERT INTO order_drops (id, order_id, user_id, seq, customer_id, customer_name, bundles, kg_per_bundle, weight_kg,
         drop_area, warehouse_id, warehouse_name, bill_no, transport_rate_paise, transport_paise,
         yarn_cost_paise, yarn_profit_paise, bill_paise, tax_paise, yarn_paid, yarn_paid_at, challan_no)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
    ).bind(
      k?.id ?? crypto.randomUUID(), orderId, uid, i + 1, d.customerId, names.drops[i]!.customer, x.bundles, x.kgPerBundle, x.weight,
      d.dropArea, d.warehouseId ?? null, names.drops[i]!.warehouse, d.billNo, x.transportRate, x.transport,
      x.yarnCost, x.yarnProfit, x.bill, x.tax, k?.yarn_paid ?? 0, k?.yarn_paid_at ?? null,
      d.challanNo === undefined ? (k?.challan_no ?? null) : d.challanNo || null,
    );
  });
}

/**
 * Driver salary is per day: one day's salary for every day the driver has at
 * least one (not cancelled) order, however many trips. Call after any change
 * to an order's driver, date or status, for the old and the new day.
 */
async function syncDriverDays(c: Context<AppEnv>, days: [string | null, string][]) {
  const db = c.env.DB;
  const uid = c.get("user").id;
  const seen = new Set<string>();
  const stmts: D1PreparedStatement[] = [];
  for (const [driverId, day] of days) {
    if (!driverId || seen.has(`${driverId}|${day}`)) continue;
    seen.add(`${driverId}|${day}`);
    const busy = `EXISTS (SELECT 1 FROM orders WHERE user_id = ?1 AND driver_id = ?2 AND order_date = ?3
                    AND status != 'cancelled' AND deleted_at IS NULL)`;
    stmts.push(
      db.prepare(`DELETE FROM driver_days WHERE user_id = ?1 AND driver_id = ?2 AND day = ?3 AND NOT ${busy}`).bind(uid, driverId, day),
      // The rate is copied the first time the day is used, so later rate changes don't rewrite old days.
      // Days whose (older) orders already carry a per-trip salary are skipped, so nothing is paid twice.
      db.prepare(
        `INSERT OR IGNORE INTO driver_days (user_id, driver_id, day, salary_paise)
         SELECT ?1, id, ?3, daily_salary_paise FROM drivers
          WHERE id = ?2 AND user_id = ?1 AND daily_salary_paise > 0 AND ${busy}
            AND NOT EXISTS (SELECT 1 FROM orders WHERE user_id = ?1 AND driver_id = ?2 AND order_date = ?3
                               AND status != 'cancelled' AND deleted_at IS NULL AND driver_salary_paise > 0)`,
      ).bind(uid, driverId, day),
    );
  }
  if (stmts.length) await db.batch(stmts);
}

async function getOrder(c: Context<AppEnv>, id: string) {
  const row = await c.env.DB.prepare(`${SELECT} WHERE o.id = ? AND o.user_id = ? AND o.deleted_at IS NULL`).bind(id, c.get("user").id).first<OrderRow>();
  if (!row) throw new HTTPException(404, { message: "Order not found" });
  return row;
}

async function loadOrder(c: Context<AppEnv>, id: string) {
  return (await withDrops(c, [await getOrder(c, id)]))[0]!;
}

// ---------- Totals for a date range (profit & loss) ----------

export async function orderTotals(db: D1Database, userId: string, from?: string, to?: string) {
  const where = ["user_id = ?", "deleted_at IS NULL"];
  const args: (string | number)[] = [userId];
  if (from) (where.push("order_date >= ?"), args.push(from));
  if (to) (where.push("order_date <= ?"), args.push(to));
  // Driver day salaries and fuel are by day, not by order.
  const dayWhere = ["user_id = ?"];
  const dayArgs: (string | number)[] = [userId];
  if (from) (dayWhere.push("day >= ?"), dayArgs.push(from));
  if (to) (dayWhere.push("day <= ?"), dayArgs.push(to));
  const fuelWhere = [...dayWhere.map((w) => w.replace("day", "fill_date")), "deleted_at IS NULL"];
  const [days, fuel] = await db.batch([
    db.prepare(`SELECT COUNT(*) AS n, SUM(salary_paise) AS paise FROM driver_days WHERE ${dayWhere.join(" AND ")}`).bind(...dayArgs),
    db.prepare(`SELECT COUNT(*) AS n, SUM(amount_paise) AS paise, SUM(litres) AS litres FROM fuel_entries WHERE ${fuelWhere.join(" AND ")}`).bind(...dayArgs),
  ]);
  const d = (days?.results?.[0] ?? {}) as { n?: number; paise?: number | null };
  const f = (fuel?.results?.[0] ?? {}) as { n?: number; paise?: number | null; litres?: number | null };
  const daySalary = d.paise ?? 0;
  const fuelPaise = f.paise ?? 0;
  const t = await db
    .prepare(
      `SELECT
         COUNT(CASE WHEN status != 'cancelled' THEN 1 END)                       AS orders,
         COUNT(CASE WHEN status = 'cancelled' THEN 1 END)                        AS cancelled,
         COUNT(CASE WHEN status != 'cancelled' AND profit_paise < 0 THEN 1 END)  AS loss_orders,
         SUM(CASE WHEN status != 'cancelled' THEN yarn_weight_kg END)            AS weight,
         SUM(CASE WHEN status != 'cancelled' THEN transport_paise END)           AS transport,
         SUM(CASE WHEN status != 'cancelled' THEN driver_salary_paise END)       AS salary,
         SUM(CASE WHEN status != 'cancelled' THEN other_exp_paise END)           AS other,
         SUM(CASE WHEN status != 'cancelled' THEN loading_paise END)             AS loading,
         SUM(CASE WHEN status != 'cancelled' THEN diesel_paise END)              AS diesel,
         SUM(CASE WHEN status != 'cancelled' THEN yarn_profit_paise END)         AS yarn_profit,
         SUM(CASE WHEN status != 'cancelled' THEN transport_profit_paise END)    AS transport_profit,
         SUM(CASE WHEN status != 'cancelled' THEN profit_paise END)              AS profit,
         SUM(CASE WHEN status != 'cancelled' AND profit_paise > 0 THEN profit_paise END) AS gross_profit,
         SUM(CASE WHEN status != 'cancelled' AND profit_paise < 0 THEN -profit_paise END) AS gross_loss,
         SUM(CASE WHEN status != 'cancelled' THEN customer_bill_paise END)       AS billed,
         SUM(CASE WHEN status != 'cancelled' THEN tax_paise END)                 AS tax,
         SUM(CASE WHEN status != 'cancelled' AND commission_type = 'earned' THEN commission_paise END) AS comm_earned,
         SUM(CASE WHEN status != 'cancelled' AND commission_type = 'paid' THEN commission_paise END)   AS comm_paid
       FROM orders WHERE ${where.join(" AND ")}`,
    )
    .bind(...args)
    .first<Record<string, number | null>>();
  const p = (k: string) => rupees(t?.[k] ?? 0);
  return {
    orders: t?.orders ?? 0,
    cancelled: t?.cancelled ?? 0,
    lossOrders: t?.loss_orders ?? 0,
    weightKg: Math.round((t?.weight ?? 0) * 1000) / 1000,
    // Income = what we earn (transport + yarn profit); expenses = driver salary + loading + other costs.
    // Commission earned is income; commission paid is an expense. Tax is neither (it's passed on).
    income: rupees((t?.transport ?? 0) + (t?.yarn_profit ?? 0) + (t?.comm_earned ?? 0)),
    expenses: rupees(
      (t?.salary ?? 0) + daySalary + (t?.loading ?? 0) + (t?.diesel ?? 0) + fuelPaise + (t?.other ?? 0) + (t?.comm_paid ?? 0),
    ),
    // Fuel filled at bunks in this period, and driver salary days (one per driver per working day).
    fuel: rupees(fuelPaise),
    fuelFills: f.n ?? 0,
    fuelLitres: Math.round((f.litres ?? 0) * 100) / 100,
    salaryDays: d.n ?? 0,
    daySalary: rupees(daySalary),
    dieselCharge: p("diesel"),
    commissionEarned: p("comm_earned"),
    commissionPaid: p("comm_paid"),
    taxCollected: p("tax"),
    loadingCharge: p("loading"),
    transportCharge: p("transport"),
    driverSalary: rupees((t?.salary ?? 0) + daySalary), // older per-order salaries + day salaries
    otherExpenses: p("other"),
    yarnProfit: p("yarn_profit"),
    transportProfit: p("transport_profit"),
    // Order profit minus the costs that aren't per order (day salaries, fuel).
    profit: rupees((t?.profit ?? 0) - daySalary - fuelPaise),
    orderProfit: p("profit"),
    grossProfit: p("gross_profit"),
    grossLoss: p("gross_loss"),
    customerBilled: p("billed"),
  };
}

// ---------- Routes ----------

const listQuery = z.object({
  from: isoDate.optional(),
  to: isoDate.optional(),
  status: z.enum(STATUSES).optional(),
  q: z.string().max(60).optional(),
  /** Yarn payment (party → mill) of one-way orders; cancelled orders are left out. */
  yarn: z.enum(["pending", "paid"]).optional(),
  limit: z.coerce.number().int().min(1).max(MAX_LIST).optional(),
});

orders.get("/", async (c) => {
  const parsed = listQuery.safeParse(c.req.query());
  if (!parsed.success) throw new HTTPException(400, { message: parsed.error.issues[0]?.message ?? "Invalid filter" });
  const { from, to, status, q, yarn, limit } = parsed.data;
  const uid = c.get("user").id;

  const where = ["o.user_id = ?", "o.deleted_at IS NULL"];
  const args: (string | number)[] = [uid];
  if (from) (where.push("o.order_date >= ?"), args.push(from));
  if (to) (where.push("o.order_date <= ?"), args.push(to));
  if (status) (where.push("o.status = ?"), args.push(status));
  if (yarn) {
    // pending: some drop still unpaid; paid: every drop paid.
    where.push(
      `o.mode = 'one_way' AND o.status != 'cancelled' AND ${yarn === "paid" ? "NOT " : ""}EXISTS (SELECT 1 FROM order_drops x WHERE x.order_id = o.id AND x.yarn_paid = 0)`,
    );
  }
  const term = (q ?? "").trim();
  if (term) {
    const like = `%${term.replace(/[\\%_]/g, (m) => `\\${m}`)}%`;
    const cols = ["COALESCE(s.name, o.supplier_name)", "COALESCE(v.number, o.vehicle_number)", "COALESCE(d.name, o.driver_name)"];
    // Party, drop point and bill no. live on the drops.
    const dropCols = ["COALESCE(xc.name, x.customer_name)", "COALESCE(x.drop_area, '')", "COALESCE(x.warehouse_name, '')", "COALESCE(x.bill_no, '')"];
    const likeSql = (col: string) => `${col} LIKE ? ESCAPE '\\'`;
    where.push(
      `(${cols.map(likeSql).join(" OR ")}
        OR EXISTS (SELECT 1 FROM order_drops x LEFT JOIN parties xc ON xc.id = x.customer_id
                    WHERE x.order_id = o.id AND (${dropCols.map(likeSql).join(" OR ")}))
        OR CAST(o.order_no AS TEXT) = ?)`,
    );
    args.push(...cols.map(() => like), ...dropCols.map(() => like), term.replace(/^#/, ""));
  }

  const [{ results }, totals] = await Promise.all([
    c.env.DB.prepare(`${SELECT} WHERE ${where.join(" AND ")} ORDER BY o.order_date DESC, o.order_no DESC LIMIT ${limit ?? MAX_LIST}`)
      .bind(...args)
      .all<OrderRow>(),
    orderTotals(c.env.DB, uid, from, to),
  ]);
  c.header("Cache-Control", "private, no-store");
  return c.json({ items: await withDrops(c, results), totals });
});

orders.get("/:id", async (c) => c.json({ item: await loadOrder(c, c.req.param("id")) }));

/** Order columns shared by insert and update (the order mirrors drop 1 for party, drop and bill no.). */
function orderValues(o: OrderInput, a: Amounts, names: Names) {
  const d1 = o.drops[0]!;
  return [
    o.orderDate, o.mode, o.status,
    o.supplierId, d1.customerId, o.vehicleId, o.driverId, names.supplier, names.drops[0]!.customer, names.vehicle, names.driver,
    a.yarnWeightKg, a.yarnPricePaise, a.yarnMarginPaise, a.transportPaise, a.driverSalaryPaise, a.otherExpPaise,
    a.bundles, a.kgPerBundle, d1.dropArea, a.loadingPaise,
    d1.warehouseId ?? null, names.drops[0]!.warehouse, a.taxPercent, a.tax, a.commissionRatePaise, a.commissionType, a.commission,
    d1.billNo, a.drops[0]!.transportRate, a.loadingRate, a.commissionBundleRate, a.dieselPaise,
    a.yarnCost, a.yarnProfit, a.transportProfit, a.profit, a.customerBill,
    o.notes,
  ];
}

orders.post("/", validate(orderSchema), async (c) => {
  const o = c.req.valid("json");
  const names = await resolveLinks(c, o);
  const a = amounts(o);
  const id = crypto.randomUUID();
  const uid = c.get("user").id;
  await c.env.DB.batch([
    // Next order number for this user, assigned atomically in the same statement.
    c.env.DB.prepare(
      `INSERT INTO orders (
         order_date, mode, status,
         supplier_id, customer_id, vehicle_id, driver_id, supplier_name, customer_name, vehicle_number, driver_name,
         yarn_weight_kg, yarn_price_paise, yarn_margin_paise, transport_paise, driver_salary_paise, other_exp_paise,
         bundles, kg_per_bundle, drop_area, loading_paise,
         warehouse_id, warehouse_name, tax_rate, tax_paise, commission_rate_paise, commission_type, commission_paise,
         bill_no, transport_rate_paise, loading_rate_paise, commission_bundle_paise, diesel_paise,
         yarn_cost_paise, yarn_profit_paise, transport_profit_paise, profit_paise, customer_bill_paise,
         notes, id, user_id, order_no, created_at, updated_at)
       SELECT ?, ?, ?,  ?, ?, ?, ?, ?, ?, ?, ?,  ?, ?, ?, ?, ?, ?,  ?, ?, ?, ?,  ?, ?, ?, ?, ?, ?, ?,  ?, ?, ?, ?, ?,  ?, ?, ?, ?, ?,
              ?, ?, ?, COALESCE(MAX(order_no), 0) + 1, ?, ?
       FROM orders WHERE user_id = ?`,
    ).bind(...orderValues(o, a, names), id, uid, now(), now(), uid),
    ...dropInserts(c, id, o, a, names, () => undefined),
  ]);
  await syncDriverDays(c, [[o.driverId, o.orderDate]]);
  return c.json({ item: await loadOrder(c, id) }, 201);
});

// Full update (the app's edit form sends every field, and every drop).
orders.put("/:id", validate(orderSchema), async (c) => {
  const o = c.req.valid("json");
  const id = c.req.param("id");
  const before = await getOrder(c, id); // 404 if not this user's
  const names = await resolveLinks(c, o);
  const a = amounts(o);
  const { results: old } = await c.env.DB.prepare("SELECT id, seq, yarn_paid, yarn_paid_at, challan_no FROM order_drops WHERE order_id = ?")
    .bind(id)
    .all<{ id: string; seq: number; yarn_paid: number; yarn_paid_at: number | null; challan_no: string | null }>();
  // A drop sent with its id keeps its yarn payment status; an older app's single party is drop 1.
  const keep = (d: DropInput, i: number) => (d.id ? old.find((x) => x.id === d.id) : o.legacy && i === 0 ? old.find((x) => x.seq === 1) : undefined);
  await c.env.DB.batch([
    c.env.DB.prepare(
      `UPDATE orders SET
         order_date = ?, mode = ?, status = ?,
         supplier_id = ?, customer_id = ?, vehicle_id = ?, driver_id = ?,
         supplier_name = ?, customer_name = ?, vehicle_number = ?, driver_name = ?,
         yarn_weight_kg = ?, yarn_price_paise = ?, yarn_margin_paise = ?, transport_paise = ?, driver_salary_paise = ?, other_exp_paise = ?,
         bundles = ?, kg_per_bundle = ?, drop_area = ?, loading_paise = ?,
         warehouse_id = ?, warehouse_name = ?, tax_rate = ?, tax_paise = ?, commission_rate_paise = ?, commission_type = ?, commission_paise = ?,
         bill_no = ?, transport_rate_paise = ?, loading_rate_paise = ?, commission_bundle_paise = ?, diesel_paise = ?,
         yarn_cost_paise = ?, yarn_profit_paise = ?, transport_profit_paise = ?, profit_paise = ?, customer_bill_paise = ?,
         notes = ?, updated_at = ?
       WHERE id = ? AND user_id = ?`,
    ).bind(...orderValues(o, a, names), now(), id, c.get("user").id),
    c.env.DB.prepare("DELETE FROM order_drops WHERE order_id = ?").bind(id),
    ...dropInserts(c, id, o, a, names, keep),
    syncDropsPaid(c, id),
    syncYarnPaid(c, id),
  ]);
  await syncDriverDays(c, [[before.driver_id, before.order_date], [o.driverId, o.orderDate]]);
  return c.json({ item: await loadOrder(c, id) });
});

/**
 * Each drop's paid flag from its payment log: paid once the payments cover yarn + GST.
 * A drop with no price entered (nothing due) keeps the flag it was given.
 */
const PAID_SUM = "(SELECT COALESCE(SUM(amount_paise), 0) FROM yarn_payments p WHERE p.drop_id = order_drops.id AND p.deleted_at IS NULL)";
const syncDropsPaid = (c: Context<AppEnv>, orderId: string) =>
  c.env.DB.prepare(
    `UPDATE order_drops SET
       yarn_paid    = CASE WHEN yarn_cost_paise + tax_paise > 0 THEN ${PAID_SUM} >= yarn_cost_paise + tax_paise ELSE yarn_paid END,
       yarn_paid_at = CASE WHEN yarn_cost_paise + tax_paise > 0 THEN
                        CASE WHEN ${PAID_SUM} >= yarn_cost_paise + tax_paise
                             THEN (SELECT MAX(created_at) FROM yarn_payments p WHERE p.drop_id = order_drops.id AND p.deleted_at IS NULL) END
                      ELSE yarn_paid_at END
     WHERE order_id = ?`,
  ).bind(orderId);

/** The order's own yarn_paid flag = every drop paid. */
const syncYarnPaid = (c: Context<AppEnv>, id: string) =>
  c.env.DB.prepare(
    `UPDATE orders SET yarn_paid = NOT EXISTS (SELECT 1 FROM order_drops WHERE order_id = ?1 AND yarn_paid = 0),
       yarn_paid_at = (SELECT MAX(yarn_paid_at) FROM order_drops WHERE order_id = ?1)
     WHERE id = ?1`,
  ).bind(id);

/** Today in India (YYYY-MM-DD). */
const todayIst = () => new Date(Date.now() + 5.5 * 3600 * 1000).toISOString().slice(0, 10);

// Quick status change for tracking (pending → in transit → delivered, or cancelled).
// On delivery the app can send each party's delivery challan no. with it.
const statusSchema = z.object({
  status: z.enum(STATUSES),
  challans: z.array(z.object({ dropId: z.string().min(1).max(64), challanNo: optText(40) })).max(10).optional(),
});
orders.patch("/:id/status", validate(statusSchema), async (c) => {
  const { status, challans } = c.req.valid("json");
  const id = c.req.param("id");
  const uid = c.get("user").id;
  const [res] = await c.env.DB.batch([
    c.env.DB.prepare(
      "UPDATE orders SET status = ?, updated_at = ? WHERE id = ? AND user_id = ? AND deleted_at IS NULL RETURNING driver_id, order_date",
    ).bind(status, now(), id, uid),
    ...(challans ?? []).map((x) =>
      c.env.DB.prepare("UPDATE order_drops SET challan_no = ? WHERE id = ? AND order_id = ? AND user_id = ?").bind(x.challanNo, x.dropId, id, uid),
    ),
  ]);
  const r = res?.results?.[0] as { driver_id: string | null; order_date: string } | undefined;
  if (!r) throw new HTTPException(404, { message: "Order not found" });
  await syncDriverDays(c, [[r.driver_id, r.order_date]]); // a cancelled order may free the day
  return c.json({ item: await loadOrder(c, c.req.param("id")) });
});

// ---------- Yarn payment: party → mill (one-way orders), paid in full or in parts ----------

async function oneWayOrder(c: Context<AppEnv>) {
  const order = await getOrder(c, c.req.param("id")!); // 404 if not this user's
  if (order.mode !== "one_way") throw new HTTPException(400, { message: "Yarn payment is only for one-way orders" });
  return order;
}

/** Recompute paid flags and touch the order after its payment log changed. */
const afterYarnChange = (c: Context<AppEnv>, orderId: string) => [
  syncDropsPaid(c, orderId),
  syncYarnPaid(c, orderId),
  c.env.DB.prepare("UPDATE orders SET updated_at = ? WHERE id = ?").bind(now(), orderId),
];

const yarnPaymentSchema = z
  .object({
    // Drops of orders from before v1.5 have 32-hex ids (not UUID format): accept any id.
    dropId: z.string().min(1).max(64),
    full: z.boolean().default(false), // pay whatever is still due
    amount: z.number().positive("Enter an amount more than 0").max(1e9, "Amount is too large").optional(),
    date: isoDate,
    method: z.enum(["cash", "upi", "bank", "cheque", "other"]).default("cash"),
    note: optText(300),
  })
  .refine((v) => v.full || v.amount !== undefined, { message: "Enter an amount", path: ["amount"] });

// Record a payment (full balance or a part) a party made to the mill for one drop's yarn.
orders.post("/:id/yarn-payments", validate(yarnPaymentSchema), async (c) => {
  const order = await oneWayOrder(c);
  const v = c.req.valid("json");
  const uid = c.get("user").id;
  const drop = await c.env.DB.prepare(
    `SELECT yarn_cost_paise + tax_paise AS due, yarn_paid, ${PAID_SUM} AS paid FROM order_drops WHERE id = ? AND order_id = ? AND user_id = ?`,
  ).bind(v.dropId, order.id, uid).first<{ due: number; yarn_paid: number; paid: number }>();
  if (!drop) throw new HTTPException(404, { message: "Drop not found" });

  if (drop.due <= 0) {
    // No yarn price on the order: nothing to add up, so only "paid in full" can be marked.
    if (!v.full) throw new HTTPException(400, { message: "Enter the yarn price on the order first" });
    await c.env.DB.batch([
      c.env.DB.prepare("UPDATE order_drops SET yarn_paid = 1, yarn_paid_at = ? WHERE id = ?").bind(now(), v.dropId),
      ...afterYarnChange(c, order.id),
    ]);
    return c.json({ item: await loadOrder(c, order.id) }, 201);
  }

  const balance = drop.due - drop.paid;
  if (balance <= 0) throw new HTTPException(400, { message: "This yarn payment is already paid in full" });
  const amount = v.full ? balance : toPaise(v.amount!);
  if (amount > balance) {
    throw new HTTPException(400, { message: `More than the balance of ₹${(balance / 100).toLocaleString("en-IN")}` });
  }
  // Insert only if it still fits the balance (two phones paying at once can't overpay).
  const [ins] = await c.env.DB.batch([
    c.env.DB.prepare(
      `INSERT INTO yarn_payments (id, user_id, order_id, drop_id, amount_paise, payment_date, method, note, created_at)
       SELECT ?, ?, ?, ?, ?, ?, ?, ?, ?
        WHERE (SELECT yarn_cost_paise + tax_paise FROM order_drops WHERE id = ?4)
              - (SELECT COALESCE(SUM(amount_paise), 0) FROM yarn_payments WHERE drop_id = ?4 AND deleted_at IS NULL) >= ?5`,
    ).bind(crypto.randomUUID(), uid, order.id, v.dropId, amount, v.date, v.method, v.note, now()),
    ...afterYarnChange(c, order.id),
  ]);
  if (!ins?.meta.changes) throw new HTTPException(409, { message: "The balance changed. Refresh and try again." });
  return c.json({ item: await loadOrder(c, order.id) }, 201);
});

// Remove a payment entered by mistake. It's only hidden; the balance is recalculated.
orders.delete("/:id/yarn-payments/:pid", async (c) => {
  const order = await oneWayOrder(c);
  const [r] = await c.env.DB.batch([
    c.env.DB.prepare("UPDATE yarn_payments SET deleted_at = ? WHERE id = ? AND order_id = ? AND user_id = ? AND deleted_at IS NULL")
      .bind(now(), c.req.param("pid"), order.id, c.get("user").id),
    ...afterYarnChange(c, order.id),
  ]);
  if (!r?.meta.changes) throw new HTTPException(404, { message: "Payment not found" });
  return c.json({ item: await loadOrder(c, order.id) });
});

// Older app versions (before 1.6): mark a drop (or every drop) Paid / Pending in one tap.
// Paid = a payment of whatever is still due, dated today; Pending = hide its payments.
orders.patch(
  "/:id/yarn-payment",
  validate(z.object({ status: z.enum(["pending", "paid"]), dropId: z.string().min(1).max(64).optional() })),
  async (c) => {
    const order = await oneWayOrder(c);
    const { status, dropId } = c.req.valid("json");
    const uid = c.get("user").id;
    const db = c.env.DB;
    const { results: drops } = await db.prepare(
      `SELECT id, yarn_cost_paise + tax_paise AS due, ${PAID_SUM} AS paid FROM order_drops WHERE order_id = ? AND user_id = ?${dropId ? " AND id = ?" : ""}`,
    ).bind(order.id, uid, ...(dropId ? [dropId] : [])).all<{ id: string; due: number; paid: number }>();
    if (!drops.length) throw new HTTPException(404, { message: "Drop not found" });
    const t = now();
    const stmts = drops.flatMap((d) => {
      if (status === "pending") {
        return [
          db.prepare("UPDATE yarn_payments SET deleted_at = ? WHERE drop_id = ? AND deleted_at IS NULL").bind(t, d.id),
          db.prepare("UPDATE order_drops SET yarn_paid = 0, yarn_paid_at = NULL WHERE id = ?").bind(d.id),
        ];
      }
      if (d.due <= 0) return [db.prepare("UPDATE order_drops SET yarn_paid = 1, yarn_paid_at = ? WHERE id = ?").bind(t, d.id)];
      if (d.due - d.paid <= 0) return [];
      return [
        db.prepare(
          `INSERT INTO yarn_payments (id, user_id, order_id, drop_id, amount_paise, payment_date, method, note, created_at)
           VALUES (?, ?, ?, ?, ?, ?, 'other', 'Marked paid', ?)`,
        ).bind(crypto.randomUUID(), uid, order.id, d.id, d.due - d.paid, todayIst(), t),
      ];
    });
    await db.batch([...stmts, ...afterYarnChange(c, order.id)]);
    return c.json({ item: await loadOrder(c, order.id) });
  },
);

// "Delete" only hides the order: it stays in the database but is left out of every list and total.
orders.delete("/:id", async (c) => {
  const r = await c.env.DB.prepare(
    "UPDATE orders SET deleted_at = ? WHERE id = ? AND user_id = ? AND deleted_at IS NULL RETURNING driver_id, order_date",
  )
    .bind(now(), c.req.param("id"), c.get("user").id)
    .first<{ driver_id: string | null; order_date: string }>();
  if (!r) throw new HTTPException(404, { message: "Order not found" });
  await syncDriverDays(c, [[r.driver_id, r.order_date]]);
  return c.json({ ok: true });
});
