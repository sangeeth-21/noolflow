#!/usr/bin/env python3
"""Bill no, per-bundle transport / loading / commission, diesel, commission in supplier ledger.

  python3 scripts/bundle-test.py                        # local (key from .dev.vars)
  python3 scripts/bundle-test.py https://...workers.dev  # production (key from .admin.env)
"""
import json, os, secrets, sys, time, urllib.request, urllib.error

BASE = sys.argv[1] if len(sys.argv) > 1 else "http://localhost:8787"
HERE = os.path.dirname(os.path.abspath(__file__))
keyfile = os.path.join(HERE, "..", ".dev.vars" if BASE.startswith("http://localhost") else ".admin.env")
KEY = os.environ.get("NOOLFLOW_ADMIN_KEY") or next(l.split("=", 1)[1].strip() for l in open(keyfile) if l.startswith("ADMIN_KEY="))
PASS = "Str0ngPassw0rd"
fails = 0


def call(method, path, body=None, token=None, admin=False):
    for _ in range(20):
        req = urllib.request.Request(BASE + path, method=method, data=json.dumps(body).encode() if body is not None else None)
        req.add_header("Content-Type", "application/json")
        req.add_header("User-Agent", "noolflow-bundle-test/1.0")
        if token: req.add_header("Authorization", f"Bearer {token}")
        if admin: req.add_header("X-Admin-Key", KEY)
        try:
            with urllib.request.urlopen(req) as r:
                return r.status, json.loads(r.read() or b"{}")
        except urllib.error.HTTPError as e:
            if e.code != 429: return e.code, json.loads(e.read() or b"{}")
        time.sleep(5)
    return 429, {}


def check(name, expected, actual):
    global fails
    ok = expected == actual
    if not ok: fails += 1
    print(f"{'PASS' if ok else 'FAIL'}  {name}" + ("" if ok else f"  expected {expected!r} got {actual!r}"))

phone = "9" + "".join(secrets.choice("0123456789") for _ in range(9))
s, b = call("POST", "/api/admin/users", {"phone": phone, "name": "Bundle Tester", "password": PASS}, admin=True); assert s == 201, b
uid = b["user"]["id"]
s, b = call("POST", "/api/auth/login", {"phone": phone, "password": PASS}); assert s == 200, b
tok = b["accessToken"]
try:
    L = "/api/ledger"
    def mk(path, body):
        s, b = call("POST", f"{L}/{path}", body, tok); assert s == 201, (path, b); return b["item"]["id"]
    sup = mk("suppliers", {"name": "Sri Mills", "phone": "9840000001"})
    cus = mk("customers", {"name": "Lakshmi Tex", "phone": "9840000002"})
    drv = mk("drivers", {"name": "Murugan", "phone": "9840000003"})
    veh = mk("vehicles", {"number": "TN38AB1234", "driverId": drv})
    base = {"supplierId": sup, "customerId": cus, "vehicleId": veh, "driverId": drv, "orderDate": "2026-11-20", "dropArea": "Tiruppur"}

    # 12 bundles × 40 kg = 480 kg; transport ₹60/bundle = 720; loading ₹10/bundle = 120;
    # commission ₹15/bundle = 180 (from supplier); salary 300; diesel 150; other 20
    # profit = 720 − 300 − 120 − 150 − 20 + 180 = 310; customer bill = 720 (no tax: tax is on yarn only) — commission not billed
    order = {**base, "mode": "one_way", "bundles": 12, "kgPerBundle": 40, "transportPerBundle": 60, "loadingPerBundle": 10,
             "commissionPerBundle": 15, "driverSalary": 300, "dieselCharge": 150, "otherExpenses": 20, "taxPercent": 5,
             "billNo": "INV-1042"}
    s, b = call("POST", f"{L}/orders", order, tok)
    check("order with per-bundle rates", 201, s); o = b.get("item", {})
    check("bill no saved", "INV-1042", o.get("billNo"))
    check("rates saved", (60, 10, 15), (o.get("transportPerBundle"), o.get("loadingPerBundle"), o.get("commissionPerBundle")))
    check("transport = 12 × 60", 720, o.get("transportCharge"))
    check("loading = 12 × 10", 120, o.get("loadingCharge"))
    check("commission = 12 × 15, from supplier", (180, "earned"), (o.get("commission"), o.get("commissionType")))
    check("diesel saved", 150, o.get("dieselCharge"))
    check("transport profit = 720 − 300 − 120 − 150 − 20", 130, o.get("transportProfit"))
    check("profit = 130 + 180", 310, o.get("profit"))
    check("customer bill excludes commission, no tax on transport", (720, 0, 720), (o.get("customerBill"), o.get("taxAmount"), o.get("billWithTax")))

    # Fractional rate: 7 × ₹12.35 = 86.45
    s, b = call("POST", f"{L}/orders", {**base, "mode": "one_way", "bundles": 7, "kgPerBundle": 50, "transportPerBundle": 12.35, "driverSalary": 0}, tok)
    check("7 × ₹12.35 = ₹86.45", (201, 86.45, None, None), (s, b["item"]["transportCharge"], b["item"]["billNo"], b["item"]["commissionPerBundle"]))

    # Validation
    check("rate needs bundles", 400, call("POST", f"{L}/orders", {**base, "mode": "one_way", "yarnWeightKg": 100, "transportPerBundle": 5, "driverSalary": 0}, tok)[0])
    check("transport required", 400, call("POST", f"{L}/orders", {**base, "mode": "one_way", "bundles": 1, "kgPerBundle": 10, "driverSalary": 0}, tok)[0])
    check("negative diesel rejected", 400, call("POST", f"{L}/orders", {**order, "dieselCharge": -1}, tok)[0])
    check("bill no too long", 400, call("POST", f"{L}/orders", {**order, "billNo": "X" * 41}, tok)[0])

    # Previous app version (totals, commission per kg) still works
    s, b = call("POST", f"{L}/orders", {**base, "mode": "one_way", "bundles": 2, "kgPerBundle": 100, "transportCharge": 1000,
              "loadingCharge": 50, "driverSalary": 200, "commissionPerKg": 0.5, "commissionType": "paid"}, tok)
    old = b.get("item", {})
    check("old-style order", (201, 1000, 50, 100, "paid", None, 650), (s, old.get("transportCharge"), old.get("loadingCharge"),
          old.get("commission"), old.get("commissionType"), old.get("transportPerBundle"), old.get("profit")))

    # Totals: diesel is an expense
    s, b = call("GET", f"{L}/orders", token=tok); t = b["totals"]
    check("diesel in totals", 150, t["dieselCharge"])
    check("income − expenses = profit", t["profit"], round(t["income"] - t["expenses"], 2))
    check("search by bill no", [o["id"]], [x["id"] for x in call("GET", f"{L}/orders?q=inv-1042", token=tok)[1]["items"]])

    # Supplier ledger: commission received is a debit (supplier owes us). Paid (old style) commission is not.
    s, st = call("GET", f"{L}/statement/supplier/{sup}", token=tok)
    comm = [e for e in st["entries"] if e["type"] == "commission"]
    check("one commission line, debit 180, with bill no", (1, 180, "INV-1042"), (len(comm), comm[0]["debit"], comm[0]["meta"]["billNo"]))
    check("supplier balance −180 (they owe us)", -180, st["balance"])
    s, bal = call("GET", f"{L}/balances", token=tok)
    check("balances: supplier −180, to receive from suppliers 180", (-180, 180), (bal["supplier"][sup], bal["totals"]["toReceiveSuppliers"]))

    # Customer ledger: no commission, transport + tax only
    s, st = call("GET", f"{L}/statement/customer/{cus}", token=tok)
    line = next(e for e in st["entries"] if e.get("orderId") == o["id"])
    check("customer debited the bill only", 720, line["debit"])
    # Driver ledger: salary + loading (diesel not to the driver)
    s, st = call("GET", f"{L}/statement/driver/{drv}", token=tok)
    line = next(e for e in st["entries"] if e.get("orderId") == o["id"])
    check("driver credited salary + loading (no diesel)", 420, line["credit"])

    # Cancelling removes the commission from the supplier ledger
    call("PATCH", f"{L}/orders/{o['id']}/status", {"status": "cancelled"}, tok)
    s, st = call("GET", f"{L}/statement/supplier/{sup}", token=tok)
    check("cancelled order: no commission line", 0, len([e for e in st["entries"] if e["type"] == "commission"]))

    # Editing recalculates from the rates
    s, b = call("PUT", f"{L}/orders/{o['id']}", {**order, "bundles": 10, "status": "delivered"}, tok)
    check("edit: 10 bundles → transport 600, commission 150", (200, 600, 150), (s, b["item"]["transportCharge"], b["item"]["commission"]))
finally:
    call("DELETE", f"/api/admin/users/{uid}", admin=True)

print("ALL PASSED" if fails == 0 else f"{fails} FAILED")
sys.exit(1 if fails else 0)
