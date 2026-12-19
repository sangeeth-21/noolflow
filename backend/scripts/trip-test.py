#!/usr/bin/env python3
"""Several parties in one order (drops), GST on yarn only (one-way: on the yarn payment),
driver salary once per day, and fuel at petrol bunks.

  python3 scripts/trip-test.py                        # local (key from .dev.vars)
  python3 scripts/trip-test.py https://...workers.dev  # production (key from .admin.env)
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
        req.add_header("User-Agent", "noolflow-trip-test/1.0")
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


uid, tok = new_user("Trip Tester")
uid2, tok2 = new_user("Other Tester")
L = "/api/ledger"
try:
    def mk(path, body, t=tok):
        s, b = call("POST", f"{L}/{path}", body, t); assert s == 201, (path, b); return b["item"]["id"]
    mill = mk("suppliers", {"name": "Sri Mills", "phone": "9840000001"})
    pa = mk("customers", {"name": "Lakshmi Tex", "phone": "9840000002"})
    pb = mk("customers", {"name": "Murugan Knits", "phone": "9840000003"})
    drv = mk("drivers", {"name": "Murugan", "phone": "9840000004", "dailySalary": 800})
    veh = mk("vehicles", {"number": "TN38AB1234", "driverId": drv})
    wh = mk("warehouses", {"name": "Tiruppur Godown"})
    other_party = mk("customers", {"name": "Not yours", "phone": "9840000009"}, tok2)

    def drop(cus, bundles, **kw):
        return {"customerId": cus, "bundles": bundles, "kgPerBundle": 50, "transportPerBundle": 50, **kw}
    base = {"supplierId": mill, "vehicleId": veh, "driverId": drv, "orderDate": "2026-12-01"}

    # ---------------- Two-way, two parties in one order ----------------
    # A: 6 × 50 = 300 kg → cost 60,000, profit 600, transport 300 → bill 60,900, GST 5% of yarn 60,600 = 3,030
    # B: 4 × 50 = 200 kg → cost 40,000, profit 400, transport 200 → bill 40,600, GST 2,020
    s, b = call("POST", f"{L}/orders", {**base, "mode": "two_way", "yarnPricePerKg": 200, "yarnProfitPerKg": 2, "taxPercent": 5,
              "loadingPerBundle": 10, "commissionPerBundle": 5,
              "drops": [drop(pa, 6, billNo="INV-1", warehouseId=wh), drop(pb, 4, billNo="INV-2", dropArea="Avinashi")]}, tok)
    o = b.get("item", {})
    check("two-party order created", 201, s)
    d = o.get("drops", [])
    check("two drops, in order", (["Lakshmi Tex", "Murugan Knits"], [1, 2]), ([x["customer"]["name"] for x in d], [x["seq"] for x in d]))
    check("order totals: 500 kg, 10 bundles, transport 500", (500, 10, 50, 500), (o.get("yarnWeightKg"), o.get("bundles"), o.get("kgPerBundle"), o.get("transportCharge")))
    check("drop A: bill 60,900 + GST 3,030 on yarn only", (60900, 3030, 63930, "INV-1", "Tiruppur Godown"),
          (d[0]["bill"], d[0]["taxAmount"], d[0]["billWithTax"], d[0]["billNo"], (d[0]["warehouse"] or {}).get("name")))
    check("drop B: bill 40,600 + GST 2,020", (40600, 2020, 42620, "Avinashi"), (d[1]["bill"], d[1]["taxAmount"], d[1]["billWithTax"], d[1]["dropArea"]))
    check("order: bill 1,01,500, tax 5,050", (101500, 5050), (o.get("customerBill"), o.get("taxAmount")))
    # profit = transport 500 − loading 10 × 10 + yarn profit 1,000 + commission 5 × 10 = 1,450 (day salary is separate)
    check("order profit 1,450 (loading & commission × all bundles)", (100, 50, 1450), (o.get("loadingCharge"), o.get("commission"), o.get("profit")))
    check("no yarn payment status on two-way", (None, None), (o.get("yarnPayment"), d[0]["yarnPayment"]))

    s, st = call("GET", f"{L}/statement/customer/{pa}", token=tok)
    check("party A ledger: only their part", (63930, 1), (st["balance"], len(st["entries"])))
    line = st["entries"][0]
    check("party A line: bill no, weight, tax", ("INV-1", 300, 3030, 60600), (line["meta"]["billNo"], line["meta"]["weightKg"], line["meta"]["tax"], line["meta"]["yarnValue"]))
    s, st = call("GET", f"{L}/statement/customer/{pb}", token=tok)
    check("party B ledger: only their part", 42620, st["balance"])
    s, st = call("GET", f"{L}/statement/supplier/{mill}", token=tok)
    check("mill: yarn 1,00,000 − commission 50", 99950, st["balance"])
    s, bal = call("GET", f"{L}/balances", token=tok)
    check("balances per party", (63930, 42620), (bal["customer"][pa], bal["customer"][pb]))
    s, b = call("GET", f"{L}/orders?q=Murugan%20Knits", token=tok)
    check("search finds the order by its second party", [o["id"]], [x["id"] for x in b["items"]])
    s, b = call("GET", f"{L}/orders?q=INV-2", token=tok)
    check("search by the second bill no.", [o["id"]], [x["id"] for x in b["items"]])

    # Edit: drop B gets 5 bundles; ids are kept
    s, b = call("PUT", f"{L}/orders/{o['id']}", {**base, "mode": "two_way", "yarnPricePerKg": 200, "yarnProfitPerKg": 2, "taxPercent": 5,
              "drops": [{**drop(pa, 6), "id": d[0]["id"]}, {**drop(pb, 5), "id": d[1]["id"]}]}, tok)
    e = b.get("item", {})
    check("edit keeps drop ids, B now 250 kg", (200, [d[0]["id"], d[1]["id"]], 250, 550), (s, [x["id"] for x in e["drops"]], e["drops"][1]["weightKg"], e["yarnWeightKg"]))
    # Edit down to one party
    s, b = call("PUT", f"{L}/orders/{o['id']}", {**base, "mode": "two_way", "yarnPricePerKg": 200, "yarnProfitPerKg": 2,
              "drops": [{**drop(pa, 6), "id": d[0]["id"]}]}, tok)
    check("remove a drop", (200, 1), (s, len(b["item"]["drops"])))
    s, st = call("GET", f"{L}/statement/customer/{pb}", token=tok)
    check("removed party's ledger is empty", (0, 0), (st["balance"], len(st["entries"])))

    # ---------------- One-way: GST goes on the yarn payment, not our bill ----------------
    s, b = call("POST", f"{L}/orders", {**base, "mode": "one_way", "yarnPricePerKg": 200, "taxPercent": 5,
              "drops": [drop(pa, 2), drop(pb, 3)]}, tok)
    w = b.get("item", {})
    wd = w.get("drops", [])
    check("one-way: our bill is transport only, no tax", (201, 250, 0, 250), (s, w.get("customerBill"), w.get("taxAmount"), w.get("billWithTax")))
    check("one-way drop A: yarn 20,000 + GST 1,000 to the mill", (21000, 20000, 1000, "pending"),
          tuple(wd[0]["yarnPayment"][k] for k in ("amount", "yarnValue", "tax", "status")))
    check("one-way order total yarn payment 52,500", (52500, 2500, "pending"), tuple(w["yarnPayment"][k] for k in ("amount", "tax", "status")))
    s, b = call("PATCH", f"{L}/orders/{w['id']}/yarn-payment", {"status": "paid", "dropId": wd[0]["id"]}, tok)
    check("one drop paid → order still pending", ("paid", "pending", "pending"),
          (b["item"]["drops"][0]["yarnPayment"]["status"], b["item"]["drops"][1]["yarnPayment"]["status"], b["item"]["yarnPayment"]["status"]))
    s, b = call("GET", f"{L}/orders?yarn=pending", token=tok)
    check("yarn=pending lists it", True, w["id"] in [x["id"] for x in b["items"]])
    s, b = call("PATCH", f"{L}/orders/{w['id']}/yarn-payment", {"status": "paid", "dropId": wd[1]["id"]}, tok)
    check("both paid → order paid", "paid", b["item"]["yarnPayment"]["status"])
    s, b = call("GET", f"{L}/orders?yarn=pending", token=tok)
    check("yarn=pending no longer lists it", False, w["id"] in [x["id"] for x in b["items"]])
    check("unknown drop id → 404", 404, call("PATCH", f"{L}/orders/{w['id']}/yarn-payment", {"status": "paid", "dropId": o["id"]}, tok)[0])
    s, b = call("PUT", f"{L}/orders/{w['id']}", {**base, "mode": "one_way", "yarnPricePerKg": 200, "taxPercent": 5,
              "drops": [{**drop(pa, 2), "id": wd[0]["id"]}, {**drop(pb, 3), "id": wd[1]["id"]}]}, tok)
    check("edit keeps paid status of each drop", ["paid", "paid"], [x["yarnPayment"]["status"] for x in b["item"]["drops"]])
    s, b = call("PATCH", f"{L}/orders/{w['id']}/yarn-payment", {"status": "pending"}, tok)
    check("without dropId: every drop changes", ["pending", "pending"], [x["yarnPayment"]["status"] for x in b["item"]["drops"]])

    # ---------------- Driver salary: once per day ----------------
    # Two orders on 2026-12-01 so far (the two-way and the one-way) → one day's salary
    s, st = call("GET", f"{L}/statement/driver/{drv}", token=tok)
    salary = [x for x in st["entries"] if x["type"] == "salary"]
    check("2 trips on one day → one day's salary of 800", ([800], [2]), ([x["credit"] for x in salary], [x["meta"]["trips"] for x in salary]))
    s, b = call("POST", f"{L}/orders", {**base, "mode": "one_way", "drops": [drop(pa, 1)]}, tok)
    third = b["item"]["id"]
    s, st = call("GET", f"{L}/statement/driver/{drv}", token=tok)
    check("3rd trip same day: still one day's salary", [800], [x["credit"] for x in st["entries"] if x["type"] == "salary"])
    s, b = call("POST", f"{L}/orders", {**base, "orderDate": "2026-12-02", "mode": "one_way", "drops": [drop(pa, 1)]}, tok)
    nextday = b["item"]["id"]
    s, bal = call("GET", f"{L}/balances", token=tok)
    check("next day → 2 days = 1,600 to pay the driver", 1600, bal["driver"][drv])
    s, b = call("GET", f"{L}/orders?from=2026-12-01&to=2026-12-01", token=tok)
    t = b["totals"]
    check("P&L day: 1 salary day of 800, profit = orders − 800", (1, 800, round(t["orderProfit"] - 800, 2)), (t["salaryDays"], t["daySalary"], t["profit"]))
    check("income − expenses = profit", t["profit"], round(t["income"] - t["expenses"], 2))
    call("PATCH", f"{L}/orders/{nextday}/status", {"status": "cancelled"}, tok)
    s, bal = call("GET", f"{L}/balances", token=tok)
    check("cancelling the only trip of a day removes that day", 800, bal["driver"][drv])
    call("PATCH", f"{L}/orders/{nextday}/status", {"status": "pending"}, tok)
    s, bal = call("GET", f"{L}/balances", token=tok)
    check("un-cancelling brings it back", 1600, bal["driver"][drv])
    call("DELETE", f"{L}/orders/{nextday}", token=tok)
    s, bal = call("GET", f"{L}/balances", token=tok)
    check("deleting it removes the day", 800, bal["driver"][drv])
    s, b = call("PUT", f"{L}/orders/{third}", {**base, "orderDate": "2026-12-03", "mode": "one_way", "drops": [drop(pa, 1)]}, tok)
    s, bal = call("GET", f"{L}/balances", token=tok)
    check("moving a trip to another day adds that day", 1600, bal["driver"][drv])
    # Rate change: old days keep their rate; a driver set up later gets past days filled in
    call("PATCH", f"{L}/drivers/{drv}", {"dailySalary": 1000}, tok)
    s, b = call("GET", f"{L}/drivers", token=tok)
    check("driver shows salary per day", 1000, next(x for x in b["items"] if x["id"] == drv)["dailySalary"])
    s, bal = call("GET", f"{L}/balances", token=tok)
    check("old days keep the old rate", 1600, bal["driver"][drv])
    drv2 = mk("drivers", {"name": "Selvam", "phone": "9840000005"})
    call("POST", f"{L}/orders", {**base, "driverId": drv2, "orderDate": "2026-12-04", "mode": "one_way", "drops": [drop(pa, 1)]}, tok)
    s, bal = call("GET", f"{L}/balances", token=tok)
    check("no salary per day set → nothing to pay", 0, bal["driver"].get(drv2, 0))
    call("PATCH", f"{L}/drivers/{drv2}", {"dailySalary": 700}, tok)
    s, bal = call("GET", f"{L}/balances", token=tok)
    check("setting it later fills in his working days", 700, bal["driver"].get(drv2))
    # An older-style order that already carries a trip salary: no day salary on top for that day.
    call("POST", f"{L}/orders", {**base, "driverId": drv2, "orderDate": "2026-12-09", "mode": "one_way", "driverSalary": 300,
                                 "drops": [drop(pa, 1)]}, tok)
    s, bal = call("GET", f"{L}/balances", token=tok)
    check("trip salary already on the order → no extra day salary", 700 + 300, bal["driver"].get(drv2))

    # ---------------- Fuel at a petrol bunk, on credit ----------------
    bunk = mk("bunks", {"name": "HP Bunk Palladam", "phone": "9840000006"})
    check("duplicate bunk name", 409, call("POST", f"{L}/bunks", {"name": "HP Bunk Palladam"}, tok)[0])
    s, b = call("POST", f"{L}/fuel", {"fillDate": "2026-12-01", "vehicleId": veh, "bunkId": bunk, "litres": 50, "amount": 5000, "billNo": "F-1"}, tok)
    f = b.get("item", {})
    check("fuel fill saved", (201, 5000, 50, 100, "HP Bunk Palladam", "TN 38 AB 1234"),
          (s, f.get("amount"), f.get("litres"), f.get("rate"), f["bunk"]["name"], f["vehicle"]["number"]))
    call("POST", f"{L}/fuel", {"fillDate": "2026-12-05", "vehicleId": veh, "bunkId": bunk, "amount": 3000}, tok)
    s, bal = call("GET", f"{L}/balances", token=tok)
    check("bunk: to pay 8,000", (8000, 8000), (bal["bunk"][bunk], bal["totals"]["toPayBunks"]))
    s, b = call("POST", f"{L}/payments", {"partyKind": "bunk", "partyId": bunk, "paymentDate": "2026-12-06", "amount": 6000, "method": "upi"}, tok)
    check("pay the bunk", (201, "debit"), (s, b["item"]["side"]))
    s, st = call("GET", f"{L}/statement/bunk/{bunk}", token=tok)
    check("bunk statement: 2 fills + 1 payment, balance 2,000", (2000, ["payment", "fuel", "fuel"]), (st["balance"], [x["type"] for x in st["entries"]]))
    check("fuel line details", ("F-1", 50), (st["entries"][-1]["ref"], st["entries"][-1]["meta"]["litres"]))
    s, b = call("GET", f"{L}/orders?from=2026-12-01&to=2026-12-01", token=tok)
    t = b["totals"]
    check("P&L day: fuel 5,000 is an expense", (5000, 1, round(t["orderProfit"] - 800 - 5000, 2)), (t["fuel"], t["fuelFills"], t["profit"]))
    s, b = call("GET", f"{L}/fuel?from=2026-12-01&to=2026-12-31", token=tok)
    check("fuel list + totals", (2, 8000, 50), (len(b["items"]), b["totals"]["amount"], b["totals"]["litres"]))
    s, b = call("GET", f"{L}/fuel?bunkId={bunk}&from=2026-12-02", token=tok)
    check("fuel filter by bunk and date", [3000], [x["amount"] for x in b["items"]])
    s, b = call("PUT", f"{L}/fuel/{f['id']}", {"fillDate": "2026-12-01", "vehicleId": veh, "bunkId": bunk, "litres": 40, "amount": 4000}, tok)
    check("edit fuel", (200, 4000, 100), (s, b["item"]["amount"], b["item"]["rate"]))
    check("other user can't see it", 404, call("GET", f"{L}/fuel/{f['id']}", token=tok2)[0])
    check("other user can't delete it", 404, call("DELETE", f"{L}/fuel/{f['id']}", token=tok2)[0])
    check("fuel: another user's bunk", 400, call("POST", f"{L}/fuel", {"fillDate": "2026-12-01", "vehicleId": veh, "bunkId": mk("bunks", {"name": "X"}, tok2), "amount": 1}, tok)[0])
    s, b = call("POST", f"{L}/fuel", {"fillDate": "2026-12-01", "vehicleId": veh, "bunkId": bunk, "amount": 0}, tok)
    check("fuel: amount must be > 0", (400, "Amount must be more than 0"), (s, b.get("message")))
    s, b = call("POST", f"{L}/fuel", {"fillDate": "2026-12-01", "vehicleId": veh, "amount": 10}, tok)
    check("fuel: bunk required", (400, "Choose a petrol bunk"), (s, b.get("message")))
    check("delete fuel", 200, call("DELETE", f"{L}/fuel/{f['id']}", token=tok)[0])
    s, bal = call("GET", f"{L}/balances", token=tok)
    check("bunk balance after delete", -3000, bal["bunk"][bunk])
    s, b = call("GET", f"{L}/summary", token=tok)
    check("summary counts bunks", 1, b["summary"]["bunks"])
    check("delete bunk", 200, call("DELETE", f"{L}/bunks/{bunk}", token=tok)[0])

    # ---------------- Validation ----------------
    s, b = call("POST", f"{L}/orders", {**base, "mode": "one_way", "drops": []}, tok)
    check("no drops", (400, "Add at least one party"), (s, b.get("message")))
    s, b = call("POST", f"{L}/orders", {**base, "mode": "one_way", "drops": [drop(pa, 1), drop(other_party, 1)]}, tok)
    check("another user's party in drop 2", (400, "Selected party not found"), (s, b.get("message")))
    s, b = call("POST", f"{L}/orders", {**base, "mode": "one_way", "drops": [{"customerId": pa, "bundles": 2, "kgPerBundle": 50}]}, tok)
    check("drop without transport", (400, "Enter the transport charge per bundle"), (s, b.get("message")))
    s, b = call("POST", f"{L}/orders", {**base, "mode": "one_way", "drops": [{"customerId": pa, "bundles": 2, "transportPerBundle": 5}]}, tok)
    check("drop without kg per bundle", (400, "Enter both the number of bundles and kg per bundle"), (s, b.get("message")))
    s, b = call("POST", f"{L}/orders", {**base, "mode": "one_way", "bundles": 1, "kgPerBundle": 10, "transportCharge": 1}, tok)
    check("old shape without a party", (400, "Choose a party"), (s, b.get("message")))
    s, b = call("GET", f"{L}/orders", token=tok2)
    check("other user sees no orders", [], b["items"])
finally:
    call("DELETE", f"/api/admin/users/{uid}", admin=True)
    call("DELETE", f"/api/admin/users/{uid2}", admin=True)

print("ALL PASSED" if fails == 0 else f"{fails} FAILED")
sys.exit(1 if fails else 0)
