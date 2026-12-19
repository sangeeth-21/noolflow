#!/usr/bin/env python3
"""Bundles, drop area, loading charge (paid to driver) and manual debit/credit entries.

  python3 scripts/features-test.py                        # local (key from .dev.vars)
  python3 scripts/features-test.py https://...workers.dev  # production (key from .admin.env)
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
        req.add_header("User-Agent", "noolflow-features-test/1.0")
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
s, b = call("POST", "/api/admin/users", {"phone": phone, "name": "Features Tester", "password": PASS}, admin=True); assert s == 201, b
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
    base = {"supplierId": sup, "customerId": cus, "vehicleId": veh, "driverId": drv, "orderDate": "2026-11-20"}

    # ---- Bundles: 10 × 50 kg = 500 kg ----
    s, b = call("POST", f"{L}/orders", {**base, "mode": "two_way", "bundles": 10, "kgPerBundle": 50, "yarnPricePerKg": 200,
              "yarnProfitPerKg": 2, "transportCharge": 5000, "driverSalary": 1500, "loadingCharge": 300,
              "dropArea": "Tiruppur, Kumaran Road"}, tok)
    check("order by bundles created", 201, s); o = b.get("item", {})
    check("bundles × kg = weight", (10, 50, 500), (o.get("bundles"), o.get("kgPerBundle"), o.get("yarnWeightKg")))
    check("drop area saved", "Tiruppur, Kumaran Road", o.get("dropArea"))
    check("loading charge saved", 300, o.get("loadingCharge"))
    check("yarn cost = 500 × 200", 100000, o.get("yarnCost"))
    check("transport profit = 5000 − 1500 − 300", 3200, o.get("transportProfit"))
    check("profit = 3200 + 500 × 2", 4200, o.get("profit"))
    check("customer bill unchanged by loading", 5000 + 100000 + 1000, o.get("customerBill"))

    # Fractional kg per bundle
    s, b = call("POST", f"{L}/orders", {**base, "mode": "one_way", "bundles": 3, "kgPerBundle": 45.5, "transportCharge": 1000,
              "driverSalary": 500, "dropArea": "Erode"}, tok)
    check("3 × 45.5 kg = 136.5 kg", (201, 136.5), (s, b.get("item", {}).get("yarnWeightKg")))

    # ---- Validation ----
    check("bundles without kg/bundle", 400, call("POST", f"{L}/orders", {**base, "mode": "one_way", "bundles": 5, "transportCharge": 1, "driverSalary": 0}, tok)[0])
    check("no bundles and no weight", 400, call("POST", f"{L}/orders", {**base, "mode": "one_way", "transportCharge": 1, "driverSalary": 0}, tok)[0])
    check("bundles must be whole", 400, call("POST", f"{L}/orders", {**base, "mode": "one_way", "bundles": 2.5, "kgPerBundle": 10, "transportCharge": 1, "driverSalary": 0}, tok)[0])
    check("negative loading rejected", 400, call("POST", f"{L}/orders", {**base, "mode": "one_way", "bundles": 1, "kgPerBundle": 10, "transportCharge": 1, "driverSalary": 0, "loadingCharge": -5}, tok)[0])

    # ---- Older app versions (weight only, no bundles/drop/loading) still work ----
    s, b = call("POST", f"{L}/orders", {**base, "mode": "one_way", "yarnWeightKg": 200, "transportCharge": 1000, "driverSalary": 500}, tok)
    old = b.get("item", {})
    check("legacy weight-only order", (201, 200, None, None, 0), (s, old.get("yarnWeightKg"), old.get("bundles"), old.get("dropArea"), old.get("loadingCharge")))

    # ---- Totals: loading is an expense ----
    s, b = call("GET", f"{L}/orders", token=tok)
    t = b["totals"]
    check("loading in totals + expenses", (300, 1500 + 300 + 500 + 500), (t["loadingCharge"], t["expenses"]))
    s, b = call("GET", f"{L}/orders?q=kumaran", token=tok)
    check("search by drop area", [o["id"]], [x["id"] for x in b["items"]])

    # ---- Driver ledger: salary + loading credited, details on the trip ----
    s, st = call("GET", f"{L}/statement/driver/{drv}", token=tok)
    trip = next(e for e in st["entries"] if e.get("orderId") == o["id"])
    check("driver credited salary + loading", 1800, trip["credit"])
    check("trip shows drop area, bundles, salary, loading",
          ("Tiruppur, Kumaran Road", 10, 1500, 300), (trip["meta"]["dropArea"], trip["meta"]["bundles"], trip["meta"]["salary"], trip["meta"]["loading"]))
    check("driver balance = (1800 + 500 + 500)", 2800, st["balance"])

    # ---- Manual debit / credit adjustments ----
    def adj(kind, pid, side, amount, note):
        return call("POST", f"{L}/payments", {"partyKind": kind, "partyId": pid, "paymentDate": "2026-11-25", "amount": amount,
                                              "method": "other", "note": note, "side": side, "entryType": "adjustment"}, tok)
    s, c0 = call("GET", f"{L}/statement/customer/{cus}", token=tok)
    s, b = adj("customer", cus, "debit", 750, "Extra unloading"); check("customer debit adjustment", (201, "debit", "adjustment"), (s, b["item"]["side"], b["item"]["entryType"]))
    s, c1 = call("GET", f"{L}/statement/customer/{cus}", token=tok)
    check("customer debit raises receivable", round(c0["balance"] + 750, 2), c1["balance"])
    adj("customer", cus, "credit", 250, "Discount")
    s, c2 = call("GET", f"{L}/statement/customer/{cus}", token=tok)
    check("customer credit lowers receivable", round(c1["balance"] - 250, 2), c2["balance"])
    check("adjustment marked in statement", "adjustment", c2["entries"][0]["ref"])

    s, d0 = call("GET", f"{L}/statement/driver/{drv}", token=tok)
    adj("driver", drv, "debit", 800, "Advance for diesel")
    adj("driver", drv, "credit", 200, "Bonus")
    s, d1 = call("GET", f"{L}/statement/driver/{drv}", token=tok)
    check("driver: debit −800, credit +200", round(d0["balance"] - 800 + 200, 2), d1["balance"])

    s, s0 = call("GET", f"{L}/statement/supplier/{sup}", token=tok)
    s, b = adj("supplier", sup, "credit", 1000, "Short supply adjustment"); pid = b["item"]["id"]
    s, s1 = call("GET", f"{L}/statement/supplier/{sup}", token=tok)
    check("supplier credit raises payable", round(s0["balance"] + 1000, 2), s1["balance"])
    s, b = call("PUT", f"{L}/payments/{pid}", {"paymentDate": "2026-11-25", "amount": 1000, "method": "other", "side": "debit"}, tok)
    s, s2 = call("GET", f"{L}/statement/supplier/{sup}", token=tok)
    check("switching side to debit", round(s0["balance"] - 1000, 2), s2["balance"])

    # Old-style payment (no side) still lands on the natural side
    call("POST", f"{L}/payments", {"partyKind": "customer", "partyId": cus, "paymentDate": "2026-11-26", "amount": 100, "method": "cash"}, tok)
    s, c3 = call("GET", f"{L}/statement/customer/{cus}", token=tok)
    check("legacy customer payment is a credit", round(c2["balance"] - 100, 2), c3["balance"])

    s, bal = call("GET", f"{L}/balances", token=tok)
    check("balances endpoint matches statements", (c3["balance"], s2["balance"], d1["balance"]),
          (bal["customer"][cus], bal["supplier"][sup], bal["driver"][drv]))
finally:
    call("DELETE", f"/api/admin/users/{uid}", admin=True)

print("ALL PASSED" if fails == 0 else f"{fails} FAILED")
sys.exit(1 if fails else 0)
