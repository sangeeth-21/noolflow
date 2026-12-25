#!/usr/bin/env python3
"""Yarn payment (party → mill) in full or in parts: every payment logged with date, method and note.

  python3 scripts/yarnpay-test.py                        # local (key from .dev.vars)
  python3 scripts/yarnpay-test.py https://...workers.dev  # production (key from .admin.env)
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
        req.add_header("User-Agent", "noolflow-yarnpay-test/1.0")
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




def sql(query):
    """Run SQL straight on the D1 database the server uses (to check rows are only hidden)."""
    import subprocess
    where = "--local" if BASE.startswith("http://localhost") else "--remote"
    out = subprocess.run(["npx", "wrangler", "d1", "execute", "noolflow-db", where, "--json", "--command", query],
                         cwd=os.path.join(HERE, ".."), capture_output=True, text=True, check=True).stdout
    return json.loads(out)[0]["results"]


def new_user(label):
    phone = "9" + "".join(secrets.choice("0123456789") for _ in range(9))
    s, b = call("POST", "/api/admin/users", {"phone": phone, "name": label, "password": PASS}, admin=True); assert s == 201, b
    s, b2 = call("POST", "/api/auth/login", {"phone": phone, "password": PASS}); assert s == 200, b2
    return b["user"]["id"], b2["accessToken"]


uid, tok = new_user("Yarn Pay Tester")
L = "/api/ledger"
try:
    def mk(path, body):
        s, b = call("POST", f"{L}/{path}", body, tok); assert s == 201, (path, b); return b["item"]["id"]
    mill = mk("suppliers", {"name": "Sri Mills", "phone": "9840000201"})
    pa = mk("customers", {"name": "Lakshmi Tex", "phone": "9840000202"})
    pb = mk("customers", {"name": "Murugan Knits", "phone": "9840000203"})
    drv = mk("drivers", {"name": "Murugan", "phone": "9840000204"})
    veh = mk("vehicles", {"number": "TN38YP1234", "driverId": drv})

    def drop(cus, bundles, **kw):
        return {"customerId": cus, "bundles": bundles, "kgPerBundle": 50, "transportPerBundle": 50, **kw}
    base = {"supplierId": mill, "vehicleId": veh, "driverId": drv, "orderDate": "2026-12-20", "mode": "one_way",
            "yarnPricePerKg": 200, "taxPercent": 5}
    # Lakshmi: 100 kg x 200 = 20,000 + 5% = 21,000. Murugan: 150 kg = 30,000 + 1,500 = 31,500.
    s, b = call("POST", f"{L}/orders", {**base, "drops": [drop(pa, 2), drop(pb, 3)]}, tok); assert s == 201, b
    o = b["item"]; oid = o["id"]; da, db_ = [d["id"] for d in o["drops"]]
    P = f"{L}/orders/{oid}/yarn-payments"
    yp = lambda item, i: item["drops"][i]["yarnPayment"]
    check("new order: nothing paid", ("pending", 21000, 0, 21000), (yp(o, 0)["status"], yp(o, 0)["amount"], yp(o, 0)["paid"], yp(o, 0)["balance"]))

    # ---- partial payments
    s, b = call("POST", P, {"dropId": da, "amount": 5000, "date": "2026-12-21", "method": "upi", "note": "UPI ref 123"}, tok)
    check("partial payment -> 201", 201, s)
    y = yp(b["item"], 0)
    check("partial: status, paid, balance", ("partial", 5000, 16000), (y["status"], y["paid"], y["balance"]))
    check("partial: logged with date, method, note", [("2026-12-21", 5000, "upi", "UPI ref 123")],
          [(p["date"], p["amount"], p["method"], p["note"]) for p in y["payments"]])
    check("order shows partial", ("partial", 5000, 47500), (b["item"]["yarnPayment"]["status"], b["item"]["yarnPayment"]["paid"], b["item"]["yarnPayment"]["balance"]))
    s, b = call("POST", P, {"dropId": da, "amount": 16000.01, "date": "2026-12-22"}, tok)
    check("more than the balance -> 400", (400, True), (s, "balance" in b.get("message", "")))
    check("amount or full required -> 400", 400, call("POST", P, {"dropId": da, "date": "2026-12-22"}, tok)[0])
    check("zero amount -> 400", 400, call("POST", P, {"dropId": da, "amount": 0, "date": "2026-12-22"}, tok)[0])
    check("bad date -> 400", 400, call("POST", P, {"dropId": da, "amount": 10, "date": "22-12-2026"}, tok)[0])
    check("unknown drop -> 404", 404, call("POST", P, {"dropId": "nope", "amount": 10, "date": "2026-12-22"}, tok)[0])
    s, b = call("POST", P, {"dropId": da, "amount": 6000, "date": "2026-12-23", "method": "cash"}, tok)
    check("second partial", ("partial", 11000, 10000), (yp(b["item"], 0)["status"], yp(b["item"], 0)["paid"], yp(b["item"], 0)["balance"]))

    # ---- pay the rest in full
    s, b = call("POST", P, {"dropId": da, "full": True, "date": "2026-12-24", "method": "bank"}, tok)
    y = yp(b["item"], 0)
    check("full pays the remaining balance", (201, "paid", 21000, 0, 10000), (s, y["status"], y["paid"], y["balance"], y["payments"][-1]["amount"]))
    check("paid drop has paidAt", True, bool(y["paidAt"]))
    check("log keeps all 3 payments in date order", ["2026-12-21", "2026-12-23", "2026-12-24"], [p["date"] for p in y["payments"]])
    check("already paid -> 400", 400, call("POST", P, {"dropId": da, "full": True, "date": "2026-12-24"}, tok)[0])
    check("order: 1 of 2 parties paid -> partial", "partial", b["item"]["yarnPayment"]["status"])
    s, lst = call("GET", f"{L}/orders?yarn=pending", token=tok)
    check("still in the pending list (party 2 unpaid)", True, any(x["id"] == oid for x in lst["items"]))

    # ---- full in one go for party 2
    s, b = call("POST", P, {"dropId": db_, "full": True, "date": "2026-12-24"}, tok)
    check("party 2 full in one go", ("paid", 31500), (yp(b["item"], 1)["status"], yp(b["item"], 1)["paid"]))
    check("order fully paid", ("paid", 52500, 0), (b["item"]["yarnPayment"]["status"], b["item"]["yarnPayment"]["paid"], b["item"]["yarnPayment"]["balance"]))
    s, lst = call("GET", f"{L}/orders?yarn=paid", token=tok)
    check("in the paid list", True, any(x["id"] == oid for x in lst["items"]))

    # ---- delete a payment entered by mistake (hidden, balance back)
    pid = yp(b["item"], 0)["payments"][1]["id"]
    s, b = call("DELETE", f"{P}/{pid}", token=tok)
    y = yp(b["item"], 0)
    check("delete a payment -> balance back, partial", (200, "partial", 15000, 6000), (s, y["status"], y["paid"], y["balance"]))
    check("deleted payment: can't delete twice", 404, call("DELETE", f"{P}/{pid}", token=tok)[0])
    check("deleted payment stays in the database (hidden)", [{"n": 1}], sql(f"SELECT COUNT(*) n FROM yarn_payments WHERE id = '{pid}' AND deleted_at IS NOT NULL"))

    # ---- editing the order re-checks the balance
    s, b = call("PUT", f"{L}/orders/{oid}", {**base, "yarnPricePerKg": 100, "drops": [drop(pa, 2, id=da), drop(pb, 3, id=db_)]}, tok)
    check("price lowered: payments now cover party 1 -> paid", ("paid", 10500), (yp(b["item"], 0)["status"], yp(b["item"], 0)["amount"]))
    s, b = call("PUT", f"{L}/orders/{oid}", {**base, "yarnPricePerKg": 300, "drops": [drop(pa, 2, id=da), drop(pb, 3, id=db_)]}, tok)
    check("price raised: party 2 back to partial", ("partial", 31500, 15750), (yp(b["item"], 1)["status"], yp(b["item"], 1)["paid"], yp(b["item"], 1)["balance"]))

    # ---- older app (one-tap Paid / Pending) still works
    s, b = call("PATCH", f"{L}/orders/{oid}/yarn-payment", {"status": "paid", "dropId": db_}, tok)
    y = yp(b["item"], 1)
    check("old app: Mark paid adds the rest", (200, "paid", 0, "Marked paid"), (s, y["status"], y["balance"], y["payments"][-1]["note"]))
    s, b = call("PATCH", f"{L}/orders/{oid}/yarn-payment", {"status": "pending", "dropId": db_}, tok)
    check("old app: Pending hides its payments", ("pending", 0, []), (yp(b["item"], 1)["status"], yp(b["item"], 1)["paid"], yp(b["item"], 1)["payments"]))

    # ---- order with no yarn price: only "paid in full" can be marked
    s, b = call("POST", f"{L}/orders", {**base, "yarnPricePerKg": 0, "drops": [drop(pa, 1)]}, tok)
    o2 = b["item"]; P2 = f"{L}/orders/{o2['id']}/yarn-payments"
    check("no price: part payment -> 400", 400, call("POST", P2, {"dropId": o2["drops"][0]["id"], "amount": 100, "date": "2026-12-24"}, tok)[0])
    s, b = call("POST", P2, {"dropId": o2["drops"][0]["id"], "full": True, "date": "2026-12-24"}, tok)
    check("no price: mark paid in full", (201, "paid"), (s, yp(b["item"], 0)["status"]))

    # ---- two-way orders have no yarn payment
    s, b = call("POST", f"{L}/orders", {**base, "mode": "two_way", "yarnProfitPerKg": 10, "drops": [drop(pa, 1)]}, tok)
    check("two-way: yarn payment -> 400", 400,
          call("POST", f"{L}/orders/{b['item']['id']}/yarn-payments", {"dropId": b["item"]["drops"][0]["id"], "full": True, "date": "2026-12-24"}, tok)[0])

    # ---- other users can't touch it
    uid2, tok2 = new_user("Other Tester")
    try:
        check("another user's order -> 404", 404, call("POST", P, {"dropId": da, "full": True, "date": "2026-12-24"}, tok2)[0])
    finally:
        call("DELETE", f"/api/admin/users/{uid2}", admin=True)
finally:
    call("DELETE", f"/api/admin/users/{uid}", admin=True)

print("ALL PASSED" if fails == 0 else f"{fails} FAILED")
