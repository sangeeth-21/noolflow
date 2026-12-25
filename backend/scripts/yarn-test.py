#!/usr/bin/env python3
"""Yarn payment status (party → mill, one-way orders) and Mill / Party names in messages.

  python3 scripts/yarn-test.py                        # local (key from .dev.vars)
  python3 scripts/yarn-test.py https://...workers.dev  # production (key from .admin.env)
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
        req.add_header("User-Agent", "noolflow-yarn-test/1.0")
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

uid, tok = new_user("Yarn Tester")
uid2, tok2 = new_user("Other Tester")
try:
    L = "/api/ledger"
    def mk(path, body):
        s, b = call("POST", f"{L}/{path}", body, tok); assert s == 201, (path, b); return b["item"]["id"]
    sup = mk("suppliers", {"name": "Sri Mills", "phone": "9840000001"})
    cus = mk("customers", {"name": "Lakshmi Tex", "phone": "9840000002"})
    drv = mk("drivers", {"name": "Murugan", "phone": "9840000003"})
    veh = mk("vehicles", {"number": "TN38AB1234", "driverId": drv})
    base = {"supplierId": sup, "customerId": cus, "vehicleId": veh, "driverId": drv, "orderDate": "2026-11-20",
            "dropArea": "Tiruppur", "bundles": 10, "kgPerBundle": 50, "transportPerBundle": 50, "driverSalary": 200}

    # One-way: 500 kg × ₹240 = ₹1,20,000 the party owes the mill
    s, b = call("POST", f"{L}/orders", {**base, "mode": "one_way", "yarnPricePerKg": 240}, tok)
    o = b["item"]
    yp = o.get("yarnPayment") or {}
    check("one-way: yarn payment pending ₹1,20,000", (201, 120000, 0, "pending", None), (s, yp.get("amount"), yp.get("tax"), yp.get("status"), yp.get("paidAt")))
    s, b = call("PATCH", f"{L}/orders/{o['id']}/yarn-payment", {"status": "paid"}, tok)
    yp = b["item"]["yarnPayment"]
    check("mark paid", (200, "paid", True), (s, yp["status"], isinstance(yp["paidAt"], int)))
    check("bad status rejected", 400, call("PATCH", f"{L}/orders/{o['id']}/yarn-payment", {"status": "half"}, tok)[0])
    check("other user can't change it", 404, call("PATCH", f"{L}/orders/{o['id']}/yarn-payment", {"status": "pending"}, tok2)[0])

    # Editing the order: the amount follows the new figures; a higher amount leaves the rest due (v1.6: paid = amounts logged)
    paid_before = b["item"]["yarnPayment"]["amount"] if "item" in b else None
    s, b = call("PUT", f"{L}/orders/{o['id']}", {**base, "mode": "one_way", "yarnPricePerKg": 250}, tok)
    check("edit raises amount to ₹1,25,000: rest is due", (200, "partial", 125000, 125000 - paid_before),
          (s, b["item"]["yarnPayment"]["status"], b["item"]["yarnPayment"]["amount"], b["item"]["yarnPayment"]["balance"]))
    s, b = call("PATCH", f"{L}/orders/{o['id']}/yarn-payment", {"status": "pending"}, tok)
    check("back to pending", ("pending", None), (b["item"]["yarnPayment"]["status"], b["item"]["yarnPayment"]["paidAt"]))

    # It's not in any of our accounts
    s, st = call("GET", f"{L}/statement/customer/{cus}", token=tok)
    check("party ledger: transport only (500), no yarn", 500, st["balance"])
    s, st = call("GET", f"{L}/statement/supplier/{sup}", token=tok)
    check("mill ledger: nothing", 0, st["balance"])

    # Two-way: yarn goes through us, so no separate status
    s, b = call("POST", f"{L}/orders", {**base, "mode": "two_way", "yarnPricePerKg": 240, "yarnProfitPerKg": 2}, tok)
    two = b["item"]
    check("two-way: no yarn payment status", None, two.get("yarnPayment"))
    check("two-way: can't set it", 400, call("PATCH", f"{L}/orders/{two['id']}/yarn-payment", {"status": "paid"}, tok)[0])

    # Pending tab filters: yarn=pending lists one-way unpaid orders only (not two-way, not cancelled)
    s, b = call("POST", f"{L}/orders", {**base, "mode": "one_way", "yarnPricePerKg": 100}, tok)
    third = b["item"]["id"]
    call("PATCH", f"{L}/orders/{third}/yarn-payment", {"status": "paid"}, tok)
    s, b = call("POST", f"{L}/orders", {**base, "mode": "one_way", "yarnPricePerKg": 100, "status": "cancelled"}, tok)
    s, b = call("GET", f"{L}/orders?yarn=pending", token=tok)
    check("yarn=pending → only the first order", (200, [o["id"]]), (s, [x["id"] for x in b["items"]]))
    s, b = call("GET", f"{L}/orders?yarn=paid", token=tok)
    check("yarn=paid → only the paid order", [third], [x["id"] for x in b["items"]])
    check("bad yarn filter rejected", 400, call("GET", f"{L}/orders?yarn=maybe", token=tok)[0])
    s, b = call("GET", f"{L}/orders?yarn=pending", token=tok2)
    check("other user sees none", [], b["items"])
    s, b = call("GET", f"{L}/orders?status=pending", token=tok)
    check("status filter still works (cancelled one excluded)", 3, len(b["items"]))

    # New names in messages
    s, b = call("POST", f"{L}/orders", {**base, "mode": "one_way", "customerId": sup}, tok)
    check("message says party", (400, "Selected party not found"), (s, b.get("message")))
    s, b = call("POST", f"{L}/orders", {**base, "mode": "one_way", "supplierId": cus}, tok)
    check("message says mill", (400, "Selected mill not found"), (s, b.get("message")))
    s, b = call("POST", f"{L}/customers", {"name": "Dup", "phone": "9840000002"}, tok)
    check("duplicate party message", (409, "You already have a party with this mobile number"), (s, b.get("message")))
    s, b = call("POST", f"{L}/suppliers", {"name": "Dup", "phone": "9840000001"}, tok)
    check("duplicate mill message", (409, "You already have a mill with this mobile number"), (s, b.get("message")))
    s, b = call("GET", f"{L}/statement/supplier/{cus}", token=tok)
    check("not-found message says Mill", (404, "Mill not found"), (s, b.get("message")))
finally:
    call("DELETE", f"/api/admin/users/{uid}", admin=True)
    call("DELETE", f"/api/admin/users/{uid2}", admin=True)

print("ALL PASSED" if fails == 0 else f"{fails} FAILED")
sys.exit(1 if fails else 0)
