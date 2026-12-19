#!/usr/bin/env python3
"""End-to-end test of orders + profit/loss. Creates throwaway users and deletes them.

  python3 scripts/orders-test.py                        # local wrangler dev (key from .dev.vars)
  python3 scripts/orders-test.py https://...workers.dev  # production (key from .admin.env)
"""
import json, os, secrets, sys, urllib.request, urllib.error

BASE = sys.argv[1] if len(sys.argv) > 1 else "http://localhost:8787"
HERE = os.path.dirname(os.path.abspath(__file__))
keyfile = os.path.join(HERE, "..", ".dev.vars" if BASE.startswith("http://localhost") else ".admin.env")
KEY = os.environ.get("NOOLFLOW_ADMIN_KEY") or next(l.split("=", 1)[1].strip() for l in open(keyfile) if l.startswith("ADMIN_KEY="))
PASS = "Str0ngPassw0rd"
fails = 0


def call(method, path, body=None, token=None, admin=False):
    # Login is rate-limited (10/min per IP): wait and retry instead of failing.
    for _ in range(20):
        status, data = _call(method, path, body, token, admin)
        if status != 429: return status, data
        import time; time.sleep(5)
    return status, data


def _call(method, path, body=None, token=None, admin=False):
    req = urllib.request.Request(BASE + path, method=method, data=json.dumps(body).encode() if body is not None else None)
    req.add_header("Content-Type", "application/json")
    # Cloudflare blocks the default "Python-urllib" User-Agent (error 1010).
    req.add_header("User-Agent", "noolflow-orders-test/1.0")
    if token: req.add_header("Authorization", f"Bearer {token}")
    if admin: req.add_header("X-Admin-Key", KEY)
    try:
        with urllib.request.urlopen(req) as r:
            return r.status, json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"{}")


def check(name, expected, actual):
    global fails
    ok = expected == actual
    if not ok: fails += 1
    print(f"{'PASS' if ok else 'FAIL'}  {name}" + ("" if ok else f"  expected {expected!r} got {actual!r}"))


def new_user(label):
    phone = "9" + "".join(secrets.choice("0123456789") for _ in range(9))
    s, b = call("POST", "/api/admin/users", {"phone": phone, "name": label, "password": PASS}, admin=True)
    assert s == 201, b
    s, b = call("POST", "/api/auth/login", {"phone": phone, "password": PASS})
    assert s == 200, b
    return b["user"]["id"], b["accessToken"]


uid, tok = new_user("Orders Tester")
uid2, tok2 = new_user("Other Tester")
try:
    L = "/api/ledger"
    def mk(path, body, t=tok):
        s, b = call("POST", f"{L}/{path}", body, t); assert s == 201, (path, b); return b["item"]["id"]

    sup = mk("suppliers", {"name": "Sri Spinning Mills", "phone": "9840000001"})
    cus = mk("customers", {"name": "Lakshmi Textiles", "phone": "9840000002"})
    drv = mk("drivers", {"name": "Murugan", "phone": "9840000003"})
    veh = mk("vehicles", {"number": "TN38AB1234", "driverId": drv})
    other_sup = mk("suppliers", {"name": "Not yours", "phone": "9840000009"}, tok2)

    base = {"supplierId": sup, "customerId": cus, "vehicleId": veh, "driverId": drv}

    # ---- One way: transport only ----
    s, b = call("POST", f"{L}/orders", {**base, "orderDate": "2026-11-01", "mode": "one_way", "yarnWeightKg": 1000,
              "yarnPricePerKg": 150, "transportCharge": 5000, "driverSalary": 1500, "otherExpenses": 500}, tok)
    check("one-way created", 201, s); o1 = b.get("item", {})
    check("order no #1", 1, o1.get("orderNo"))
    check("one-way transport profit = 5000-1500-500", 3000, o1.get("transportProfit"))
    check("one-way yarn profit is 0", 0, o1.get("yarnProfit"))
    check("one-way profit", 3000, o1.get("profit"))
    check("one-way bill = transport only", 5000, o1.get("customerBill"))
    check("snapshot names", ["Sri Spinning Mills", "Lakshmi Textiles", "TN 38 AB 1234", "Murugan"],
          [o1["supplier"]["name"], o1["customer"]["name"], o1["vehicle"]["number"], o1["driver"]["name"]])

    # ---- Two way: transport + yarn per-kg profit (fractional kg) ----
    s, b = call("POST", f"{L}/orders", {**base, "orderDate": "2026-11-15", "mode": "two_way", "yarnWeightKg": 1000.5,
              "yarnPricePerKg": 150, "yarnProfitPerKg": 2.5, "transportCharge": 5000, "driverSalary": 1500}, tok)
    check("two-way created", 201, s); o2 = b.get("item", {})
    check("order no #2", 2, o2.get("orderNo"))
    check("yarn cost = 1000.5 x 150", 150075, o2.get("yarnCost"))
    check("yarn profit = 1000.5 x 2.5", 2501.25, o2.get("yarnProfit"))
    check("two-way profit = 3500 + 2501.25", 6001.25, o2.get("profit"))
    check("two-way bill = 5000 + 150075 + 2501.25", 157576.25, o2.get("customerBill"))

    # ---- Loss ----
    s, b = call("POST", f"{L}/orders", {**base, "orderDate": "2026-10-20", "mode": "one_way", "yarnWeightKg": 200,
              "transportCharge": 1000, "driverSalary": 1500}, tok)
    check("loss order created", 201, s); o3 = b.get("item", {})
    check("loss = 1000 - 1500", -500, o3.get("profit"))

    # ---- Validation & ownership ----
    s, b = call("POST", f"{L}/orders", {**base, "orderDate": "2026-11-02", "mode": "two_way", "yarnWeightKg": 10,
              "transportCharge": 100, "driverSalary": 50}, tok)
    check("two-way needs profit per kg", 400, s)
    s, _ = call("POST", f"{L}/orders", {**base, "orderDate": "2026-11-02", "mode": "one_way", "yarnWeightKg": 0,
              "transportCharge": 100, "driverSalary": 50}, tok)
    check("weight must be > 0", 400, s)
    s, _ = call("POST", f"{L}/orders", {**base, "orderDate": "2026-02-30", "mode": "one_way", "yarnWeightKg": 1,
              "transportCharge": 1, "driverSalary": 0}, tok)
    check("invalid date rejected", 400, s)
    s, b = call("POST", f"{L}/orders", {**base, "customerId": sup, "orderDate": "2026-11-02", "mode": "one_way",
              "yarnWeightKg": 1, "transportCharge": 1, "driverSalary": 0}, tok)
    check("mill can't be used as party", (400, "Selected party not found"), (s, b.get("message")))
    s, b = call("POST", f"{L}/orders", {**base, "supplierId": other_sup, "orderDate": "2026-11-02", "mode": "one_way",
              "yarnWeightKg": 1, "transportCharge": 1, "driverSalary": 0}, tok)
    check("another user's supplier rejected", 400, s)

    # ---- Date filter + totals ----
    s, b = call("GET", f"{L}/orders?from=2026-11-01&to=2026-11-30", token=tok)
    check("November list", (200, [2, 1]), (s, [o["orderNo"] for o in b.get("items", [])]))
    t = b.get("totals", {})
    check("Nov totals: orders, profit, income, expenses",
          (2, 9001.25, 12501.25, 3500), (t.get("orders"), t.get("profit"), t.get("income"), t.get("expenses")))
    check("Nov total weight", 2000.5, t.get("weightKg"))
    s, b = call("GET", f"{L}/orders", token=tok)
    t = b.get("totals", {})
    check("all-time: 3 orders, profit 8501.25, 1 loss, gross loss 500",
          (3, 8501.25, 1, 500), (t.get("orders"), t.get("profit"), t.get("lossOrders"), t.get("grossLoss")))
    s, b = call("GET", f"{L}/orders?q=lakshmi", token=tok)
    check("search by customer", 3, len(b.get("items", [])))
    s, b = call("GET", f"{L}/orders?q=%232", token=tok)
    check("search by #order no", [2], [o["orderNo"] for o in b.get("items", [])])
    s, b = call("GET", f"{L}/orders?limit=1", token=tok)
    check("limit=1 returns newest only", [2], [o["orderNo"] for o in b.get("items", [])])
    s, _ = call("GET", f"{L}/orders?limit=0", token=tok)
    check("limit=0 rejected", 400, s)
    s, _ = call("GET", f"{L}/orders?from=2026-13-01", token=tok)
    check("bad filter date", 400, s)

    # ---- Status tracking; cancelled leaves totals ----
    s, b = call("PATCH", f"{L}/orders/{o3['id']}/status", {"status": "cancelled"}, tok)
    check("cancel loss order", (200, "cancelled"), (s, b.get("item", {}).get("status")))
    s, b = call("GET", f"{L}/orders", token=tok)
    t = b["totals"]
    check("cancelled excluded from P&L", (2, 9001.25, 1, 0), (t["orders"], t["profit"], t["cancelled"], t["lossOrders"]))

    # ---- Edit (full update recalculates) ----
    upd = {**base, "orderDate": "2026-11-01", "mode": "two_way", "yarnWeightKg": 1000, "yarnPricePerKg": 150,
           "yarnProfitPerKg": 3, "transportCharge": 5000, "driverSalary": 1500, "otherExpenses": 500, "status": "delivered"}
    s, b = call("PUT", f"{L}/orders/{o1['id']}", upd, tok)
    check("edit switches to two-way & recalculates", (200, 6000, "delivered", 1), (s, b["item"]["profit"], b["item"]["status"], b["item"]["orderNo"]))

    # ---- Dashboard P&L ----
    s, b = call("GET", f"{L}/summary?today=2026-11-15", token=tok)
    p = b.get("pnl", {})
    check("summary: today", (1, 6001.25), (p["today"]["orders"], p["today"]["profit"]))
    check("summary: this month", (2, 12001.25), (p["month"]["orders"], p["month"]["profit"]))

    # ---- Isolation ----
    s, b = call("GET", f"{L}/orders", token=tok2)
    check("other user sees no orders", (0, 0), (len(b["items"]), b["totals"]["orders"]))
    check("other user can't read", 404, call("GET", f"{L}/orders/{o1['id']}", token=tok2)[0])
    check("other user can't edit", 404, call("PUT", f"{L}/orders/{o1['id']}", upd, tok2)[0])
    check("other user can't delete", 404, call("DELETE", f"{L}/orders/{o1['id']}", token=tok2)[0])

    # ---- History survives deleting (hiding) a party ----
    call("DELETE", f"{L}/customers/{cus}", token=tok)
    s, b = call("GET", f"{L}/orders/{o2['id']}", token=tok)
    check("order keeps customer after delete (hidden only)", (cus, "Lakshmi Textiles"), (b["item"]["customer"]["id"], b["item"]["customer"]["name"]))

    check("delete order", 200, call("DELETE", f"{L}/orders/{o2['id']}", token=tok)[0])
    check("deleted order 404", 404, call("GET", f"{L}/orders/{o2['id']}", token=tok)[0])
finally:
    call("DELETE", f"/api/admin/users/{uid}", admin=True)
    call("DELETE", f"/api/admin/users/{uid2}", admin=True)

print("ALL PASSED" if fails == 0 else f"{fails} FAILED")
sys.exit(1 if fails else 0)
