#!/usr/bin/env python3
"""Tax (GST %), commission per kg (earned / paid) and warehouses.

  python3 scripts/tax-test.py                        # local (key from .dev.vars)
  python3 scripts/tax-test.py https://...workers.dev  # production (key from .admin.env)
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
        req.add_header("User-Agent", "noolflow-tax-test/1.0")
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



def new_user(label):
    phone = "9" + "".join(secrets.choice("0123456789") for _ in range(9))
    s, b = call("POST", "/api/admin/users", {"phone": phone, "name": label, "password": PASS}, admin=True); assert s == 201, b
    s, b2 = call("POST", "/api/auth/login", {"phone": phone, "password": PASS}); assert s == 200, b2
    return b["user"]["id"], b2["accessToken"]

uid, tok = new_user("Tax Tester")
uid2, tok2 = new_user("Other Tester")
try:
    L = "/api/ledger"
    def mk(path, body, t=None):
        s, b = call("POST", f"{L}/{path}", body, t or tok); assert s == 201, (path, b); return b["item"]["id"]
    sup = mk("suppliers", {"name": "Sri Mills", "phone": "9840000001"})
    cus = mk("customers", {"name": "Lakshmi Tex", "phone": "9840000002"})
    drv = mk("drivers", {"name": "Murugan", "phone": "9840000003"})
    veh = mk("vehicles", {"number": "TN38AB1234", "driverId": drv})
    base = {"supplierId": sup, "customerId": cus, "vehicleId": veh, "driverId": drv, "orderDate": "2026-11-20"}

    # ---- Warehouses ----
    s, b = call("POST", f"{L}/warehouses", {"name": "Tiruppur Godown", "address": "SIDCO, Tiruppur", "phone": "98400 55555"}, tok)
    check("create warehouse", (201, "Tiruppur Godown", "+919840055555"), (s, b["item"]["name"], b["item"]["phone"])); wh = b["item"]["id"]
    s, b = call("POST", f"{L}/warehouses", {"name": "Erode Depot"}, tok)
    check("warehouse without phone/address", (201, None, None), (s, b["item"]["phone"], b["item"]["address"])); wh2 = b["item"]["id"]
    check("duplicate warehouse name", 409, call("POST", f"{L}/warehouses", {"name": "Tiruppur Godown"}, tok)[0])
    check("warehouse needs a name", 400, call("POST", f"{L}/warehouses", {"name": ""}, tok)[0])
    check("warehouse bad phone", 400, call("POST", f"{L}/warehouses", {"name": "X", "phone": "12ab"}, tok)[0])
    s, b = call("PATCH", f"{L}/warehouses/{wh2}", {"address": "Perundurai Road"}, tok)
    check("edit warehouse keeps name", (200, "Erode Depot", "Perundurai Road"), (s, b["item"]["name"], b["item"]["address"]))
    s, b = call("GET", f"{L}/warehouses?q=sidco", token=tok)
    check("search warehouses", ["Tiruppur Godown"], [w["name"] for w in b["items"]])
    s, b = call("GET", f"{L}/summary", token=tok)
    check("summary counts warehouses", 2, b["summary"]["warehouses"])
    check("other user sees no warehouses", [], call("GET", f"{L}/warehouses", token=tok2)[1]["items"])
    check("other user can't edit warehouse", 404, call("PATCH", f"{L}/warehouses/{wh}", {"name": "hack"}, tok2)[0])

    # ---- Two-way with warehouse, 5% tax, commission earned ₹1/kg ----
    # 10 × 50 = 500 kg; yarn 200/kg → cost 100000; profit/kg 2 → 1000; transport 5000, salary 1500, loading 300
    s, b = call("POST", f"{L}/orders", {**base, "mode": "two_way", "bundles": 10, "kgPerBundle": 50, "yarnPricePerKg": 200,
              "yarnProfitPerKg": 2, "transportCharge": 5000, "driverSalary": 1500, "loadingCharge": 300, "dropArea": "Gate 2",
              "warehouseId": wh, "taxPercent": 5, "commissionPerKg": 1, "commissionType": "earned"}, tok)
    check("order with tax + commission + warehouse", 201, s); o = b.get("item", {})
    check("warehouse on order", "Tiruppur Godown", (o.get("warehouse") or {}).get("name"))
    check("bill before tax", 106000, o.get("customerBill"))
    check("tax 5% of yarn value 101000 only (not transport)", (5, 5050), (o.get("taxPercent"), o.get("taxAmount")))
    check("bill with tax", 111050, o.get("billWithTax"))
    check("commission 500 kg × ₹1", (1, "earned", 500), (o.get("commissionPerKg"), o.get("commissionType"), o.get("commission")))
    check("profit = 3200 + 1000 + 500 (tax not profit)", 4700, o.get("profit"))

    # ---- One-way, commission PAID ₹0.50/kg, 12% tax, fractional ----
    # 3 × 45.5 = 136.5 kg; transport 1000, salary 500 → 500; commission 68.25 paid → profit 431.75; no yarn on the bill → no tax
    s, b = call("POST", f"{L}/orders", {**base, "mode": "one_way", "bundles": 3, "kgPerBundle": 45.5, "transportCharge": 1000,
              "driverSalary": 500, "dropArea": "Erode", "taxPercent": 12, "commissionPerKg": 0.5, "commissionType": "paid"}, tok)
    o2 = b.get("item", {})
    check("commission paid reduces profit", (201, 68.25, 431.75), (s, o2.get("commission"), o2.get("profit")))
    check("one-way: no tax on our transport bill (12% is for the yarn payment)", (12, 0, 1000), (o2.get("taxPercent"), o2.get("taxAmount"), o2.get("billWithTax")))
    check("no warehouse → null", None, o2.get("warehouse"))

    # ---- Validation ----
    bad = {**base, "mode": "one_way", "bundles": 1, "kgPerBundle": 10, "transportCharge": 1, "driverSalary": 0}
    check("tax > 100 rejected", 400, call("POST", f"{L}/orders", {**bad, "taxPercent": 101}, tok)[0])
    check("negative tax rejected", 400, call("POST", f"{L}/orders", {**bad, "taxPercent": -1}, tok)[0])
    check("negative commission rejected", 400, call("POST", f"{L}/orders", {**bad, "commissionPerKg": -1}, tok)[0])
    check("bad commission type", 400, call("POST", f"{L}/orders", {**bad, "commissionType": "maybe"}, tok)[0])
    wh_other = mk("warehouses", {"name": "Not yours"}, tok2)
    check("another user's warehouse rejected", 400, call("POST", f"{L}/orders", {**bad, "warehouseId": wh_other}, tok)[0])

    # ---- Previous app version (no new fields) ----
    s, b = call("POST", f"{L}/orders", {**base, "mode": "one_way", "bundles": 2, "kgPerBundle": 100, "transportCharge": 2000, "driverSalary": 800, "dropArea": "Karur"}, tok)
    o3 = b.get("item", {})
    check("order without new fields", (201, 0, 0, 0, 2000, 1200, None), (s, o3.get("taxPercent"), o3.get("taxAmount"), o3.get("commission"), o3.get("billWithTax"), o3.get("profit"), o3.get("warehouse")))

    # ---- Totals ----
    s, b = call("GET", f"{L}/orders", token=tok); t = b["totals"]
    check("totals: profit", 4700 + 431.75 + 1200, t["profit"])
    check("totals: commission earned / paid / tax", (500, 68.25, 5050), (t["commissionEarned"], t["commissionPaid"], t["taxCollected"]))
    check("totals: income includes commission earned", 5000 + 1000 + 500 + 1000 + 2000, t["income"])
    check("totals: expenses include commission paid", 1500 + 300 + 500 + 68.25 + 800, t["expenses"])
    check("income − expenses = profit", t["profit"], round(t["income"] - t["expenses"], 2))
    s, b = call("GET", f"{L}/orders?q=godown", token=tok)
    check("search by warehouse", [o["id"]], [x["id"] for x in b["items"]])

    # ---- Customer ledger owes bill + tax ----
    s, st = call("GET", f"{L}/statement/customer/{cus}", token=tok)
    check("customer balance includes tax", 111050 + 1000 + 2000, st["balance"])
    line = next(e for e in st["entries"] if e.get("orderId") == o["id"])
    check("ledger line: debit with tax, tax + warehouse in details", (111050, 5050, "Tiruppur Godown"), (line["debit"], line["meta"]["tax"], line["meta"]["warehouse"]))
    check("ledger line: bill details for WhatsApp", (5000, 101000, 5), (line["meta"]["transport"], line["meta"]["yarnValue"], line["meta"]["taxRate"]))
    s, bal = call("GET", f"{L}/balances", token=tok)
    check("balances endpoint matches", st["balance"], bal["customer"][cus])
    s, st = call("GET", f"{L}/statement/supplier/{sup}", token=tok)
    check("supplier: yarn 100000 − commission received 500 (tax not here)", 99500, st["balance"])
    s, st = call("GET", f"{L}/statement/driver/{drv}", token=tok)
    check("driver ledger unaffected by tax/commission", 1800 + 500 + 800, st["balance"])

    # ---- Edit recalculates; removing the warehouse ----
    s, b = call("PUT", f"{L}/orders/{o['id']}", {**base, "mode": "two_way", "bundles": 10, "kgPerBundle": 50, "yarnPricePerKg": 200,
              "yarnProfitPerKg": 2, "transportCharge": 5000, "driverSalary": 1500, "loadingCharge": 300, "dropArea": "Gate 2",
              "warehouseId": None, "taxPercent": 18, "commissionPerKg": 0}, tok)
    e = b.get("item", {})
    check("edit: 18% tax, no commission, no warehouse", (200, 18180, 4200, None), (s, e.get("taxAmount"), e.get("profit"), e.get("warehouse")))

    # ---- Deleting (hiding) a warehouse keeps it on old orders ----
    call("PUT", f"{L}/orders/{o['id']}", {**base, "mode": "one_way", "bundles": 1, "kgPerBundle": 10, "transportCharge": 100, "driverSalary": 0, "warehouseId": wh}, tok)
    check("delete warehouse", 200, call("DELETE", f"{L}/warehouses/{wh}", token=tok)[0])
    s, b = call("GET", f"{L}/orders/{o['id']}", token=tok)
    check("order keeps warehouse (hidden, not deleted)", (wh, "Tiruppur Godown"), (b["item"]["warehouse"]["id"], b["item"]["warehouse"]["name"]))
    check("delete again 404", 404, call("DELETE", f"{L}/warehouses/{wh}", token=tok)[0])
finally:
    call("DELETE", f"/api/admin/users/{uid}", admin=True)
    call("DELETE", f"/api/admin/users/{uid2}", admin=True)

print("ALL PASSED" if fails == 0 else f"{fails} FAILED")
sys.exit(1 if fails else 0)
