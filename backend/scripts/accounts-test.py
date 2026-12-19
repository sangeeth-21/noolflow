#!/usr/bin/env python3
"""End-to-end test of party ledgers (credit/debit statements) and payments.

  python3 scripts/accounts-test.py                        # local (key from .dev.vars)
  python3 scripts/accounts-test.py https://...workers.dev  # production (key from .admin.env)
"""
import json, os, secrets, sys, time, urllib.request, urllib.error

BASE = sys.argv[1] if len(sys.argv) > 1 else "http://localhost:8787"
HERE = os.path.dirname(os.path.abspath(__file__))
keyfile = os.path.join(HERE, "..", ".dev.vars" if BASE.startswith("http://localhost") else ".admin.env")
KEY = os.environ.get("NOOLFLOW_ADMIN_KEY") or next(l.split("=", 1)[1].strip() for l in open(keyfile) if l.startswith("ADMIN_KEY="))
PASS = "Str0ngPassw0rd"
fails = 0


def call(method, path, body=None, token=None, admin=False):
    for _ in range(20):  # login is rate-limited: wait and retry on 429
        req = urllib.request.Request(BASE + path, method=method, data=json.dumps(body).encode() if body is not None else None)
        req.add_header("Content-Type", "application/json")
        req.add_header("User-Agent", "noolflow-accounts-test/1.0")  # Cloudflare blocks Python's default UA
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
    s, b = call("POST", "/api/auth/login", {"phone": phone, "password": PASS}); assert s == 200, b
    return b["user"]["id"], b["accessToken"]


uid, tok = new_user("Accounts Tester")
uid2, tok2 = new_user("Other Tester")
try:
    L = "/api/ledger"
    def mk(path, body, t=tok):
        s, b = call("POST", f"{L}/{path}", body, t); assert s in (200, 201), (path, b); return b["item"]["id"]

    sup = mk("suppliers", {"name": "Sri Mills", "phone": "9840000001"})
    cus = mk("customers", {"name": "Lakshmi Tex", "phone": "9840000002"})
    drv = mk("drivers", {"name": "Murugan", "phone": "9840000003"})
    veh = mk("vehicles", {"number": "TN38AB1234", "driverId": drv})
    base = {"supplierId": sup, "customerId": cus, "vehicleId": veh, "driverId": drv}

    # Oct: one-way (bill 5000, salary 1500)   Nov: two-way (bill 157576.25, yarn 150075, salary 1500)
    o1 = mk("orders", {**base, "orderDate": "2026-10-20", "mode": "one_way", "yarnWeightKg": 1000, "yarnPricePerKg": 150,
                       "transportCharge": 5000, "driverSalary": 1500})
    o2 = mk("orders", {**base, "orderDate": "2026-11-15", "mode": "two_way", "yarnWeightKg": 1000.5, "yarnPricePerKg": 150,
                       "yarnProfitPerKg": 2.5, "transportCharge": 5000, "driverSalary": 1500})
    # A cancelled order must not appear anywhere
    o3 = mk("orders", {**base, "orderDate": "2026-11-16", "mode": "two_way", "yarnWeightKg": 10, "yarnPricePerKg": 100,
                       "yarnProfitPerKg": 1, "transportCharge": 999, "driverSalary": 999, "status": "cancelled"})

    def pay(kind, pid, date, amount, method="cash", t=tok):
        return call("POST", f"{L}/payments", {"partyKind": kind, "partyId": pid, "paymentDate": date, "amount": amount, "method": method}, t)

    s, b = pay("customer", cus, "2026-11-01", 5000, "upi"); check("customer payment recorded", (201, 5000, "upi"), (s, b["item"]["amount"], b["item"]["method"]))
    cpay = b["item"]["id"]
    s, _ = pay("supplier", sup, "2026-11-20", 100000, "bank"); check("supplier payment recorded", 201, s)
    s, b = pay("driver", drv, "2026-11-10", 2000); check("driver advance recorded", 201, s)
    dpay = b["item"]["id"]

    # ---- Validation & ownership ----
    check("amount must be > 0", 400, pay("customer", cus, "2026-11-01", 0)[0])
    check("customer id used as supplier", 404, pay("supplier", cus, "2026-11-01", 10)[0])
    check("bad date", 400, pay("customer", cus, "2026-02-30", 10)[0])
    check("other user can't pay my customer", 404, pay("customer", cus, "2026-11-01", 10, t=tok2)[0])

    # ---- Customer: Dr bills, Cr receipts → to receive ----
    s, st = call("GET", f"{L}/statement/customer/{cus}", token=tok)
    check("customer statement", 200, s)
    check("customer Dr/Cr totals", (162576.25, 5000), (st["debit"], st["credit"]))
    check("customer balance to receive", 157576.25, st["balance"])
    check("customer entries newest first", ["#2", "upi", "#1"], [e["ref"] for e in st["entries"]])
    check("customer running balance", [157576.25, 0, 5000], [e["balance"] for e in st["entries"]])
    check("cancelled order excluded", False, any(e.get("orderId") == o3 for e in st["entries"]))

    # ---- Date filter + opening balance ----
    s, st = call("GET", f"{L}/statement/customer/{cus}?from=2026-11-01&to=2026-11-30", token=tok)
    check("Nov opening = Oct bill", 5000, st["opening"])
    check("Nov entries", ["#2", "upi"], [e["ref"] for e in st["entries"]])
    check("Nov closing", 157576.25, st["closing"])
    s, st = call("GET", f"{L}/statement/customer/{cus}?from=2026-10-01&to=2026-10-31", token=tok)
    check("Oct closing (later entries ignored)", (0, 5000, 157576.25), (st["opening"], st["closing"], st["balance"]))

    # ---- Supplier: Cr yarn value (two-way only), Dr payments → to pay ----
    s, st = call("GET", f"{L}/statement/supplier/{sup}", token=tok)
    check("supplier only two-way yarn credited", (150075, 100000), (st["credit"], st["debit"]))
    check("supplier balance to pay", 50075, st["balance"])

    # ---- Driver: Cr trip salary, Dr advances ----
    s, st = call("GET", f"{L}/statement/driver/{drv}", token=tok)
    check("driver Cr salaries / Dr paid", (3000, 2000), (st["credit"], st["debit"]))
    check("driver balance to pay", 1000, st["balance"])
    check("driver running balance (old→new: +1500, −2000, +1500)", [1000, -500, 1500], [e["balance"] for e in st["entries"]])

    # ---- Balances endpoint (directory badges) ----
    s, b = call("GET", f"{L}/balances", token=tok)
    check("balances map", (157576.25, 50075, 1000), (b["customer"][cus], b["supplier"][sup], b["driver"][drv]))
    check("balance totals", {"toReceive": 157576.25, "toPaySuppliers": 50075, "toPayDrivers": 1000, "toReceiveSuppliers": 0, "toPayBunks": 0}, b["totals"])

    # ---- Edit / delete payments ----
    s, b = call("PUT", f"{L}/payments/{cpay}", {"paymentDate": "2026-11-02", "amount": 7576.25, "method": "cash", "note": "part"}, tok)
    check("edit payment", (200, 7576.25, "part"), (s, b["item"]["amount"], b["item"]["note"]))
    s, st = call("GET", f"{L}/statement/customer/{cus}", token=tok)
    check("statement after edit", 200, s)
    if s != 200: print("   response:", st)
    check("balance after edit", 155000, st.get("balance"))
    check("other user can't edit payment", 404, call("PUT", f"{L}/payments/{cpay}", {"paymentDate": "2026-11-02", "amount": 1, "method": "cash"}, tok2)[0])
    check("other user can't delete payment", 404, call("DELETE", f"{L}/payments/{dpay}", token=tok2)[0])
    check("delete payment", 200, call("DELETE", f"{L}/payments/{dpay}", token=tok)[0])
    s, st = call("GET", f"{L}/statement/driver/{drv}", token=tok)
    check("driver balance after delete", 3000, st["balance"])

    # ---- Cancelling an order removes it from the ledger ----
    call("PATCH", f"{L}/orders/{o2}/status", {"status": "cancelled"}, tok)
    s, st = call("GET", f"{L}/statement/supplier/{sup}", token=tok)
    check("supplier after cancelling two-way order", -100000, st["balance"])

    # ---- Isolation ----
    check("other user can't read statement", 404, call("GET", f"{L}/statement/customer/{cus}", token=tok2)[0])
    s, b = call("GET", f"{L}/balances", token=tok2)
    check("other user balances empty", ({}, {}, {}), (b["customer"], b["supplier"], b["driver"]))
    check("unknown party type", 400, call("GET", f"{L}/statement/vehicle/{veh}", token=tok)[0])
finally:
    call("DELETE", f"/api/admin/users/{uid}", admin=True)
    call("DELETE", f"/api/admin/users/{uid2}", admin=True)

print("ALL PASSED" if fails == 0 else f"{fails} FAILED")
sys.exit(1 if fails else 0)
