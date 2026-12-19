#!/usr/bin/env python3
"""Delete only hides records; delivery challan no.; Mark paid on drops of older orders.

  python3 scripts/hide-test.py                        # local (key from .dev.vars)
  python3 scripts/hide-test.py https://...workers.dev  # production (key from .admin.env)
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
        req.add_header("User-Agent", "noolflow-hide-test/1.0")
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


uid, tok = new_user("Hide Tester")
L = "/api/ledger"
try:
    def mk(path, body):
        s, b = call("POST", f"{L}/{path}", body, tok); assert s == 201, (path, b); return b["item"]["id"]
    mill = mk("suppliers", {"name": "Sri Mills", "phone": "9840000101"})
    pa = mk("customers", {"name": "Lakshmi Tex", "phone": "9840000102"})
    pb = mk("customers", {"name": "Murugan Knits", "phone": "9840000103"})
    drv = mk("drivers", {"name": "Murugan", "phone": "9840000104", "dailySalary": 800})
    veh = mk("vehicles", {"number": "TN38AB4321", "driverId": drv})
    bunk = mk("bunks", {"name": "HP Bunk"})
    wh = mk("warehouses", {"name": "Godown 1"})

    def drop(cus, bundles, **kw):
        return {"customerId": cus, "bundles": bundles, "kgPerBundle": 50, "transportPerBundle": 50, **kw}
    base = {"supplierId": mill, "vehicleId": veh, "driverId": drv, "orderDate": "2026-12-10", "mode": "one_way",
            "yarnPricePerKg": 200, "taxPercent": 5}

    # ---------------- Mark paid on drops of orders from before v1.5 ----------------
    s, b = call("POST", f"{L}/orders", {**base, "drops": [drop(pa, 2), drop(pb, 3)]}, tok)
    o = b["item"]
    legacy_id = secrets.token_hex(16)  # what migration 0013 gave old orders' drops (not UUID format)
    sql(f"UPDATE order_drops SET id = '{legacy_id}' WHERE id = '{o['drops'][0]['id']}'")
    s, b = call("PATCH", f"{L}/orders/{o['id']}/yarn-payment", {"status": "paid", "dropId": legacy_id}, tok)
    check("mark paid on an older drop id", (200, ["paid", "pending"]), (s, [d["yarnPayment"]["status"] for d in b.get("item", {}).get("drops", [])]))
    s, b = call("PUT", f"{L}/orders/{o['id']}", {**base, "drops": [drop(pa, 2, id=legacy_id), drop(pb, 3, id=o["drops"][1]["id"])]}, tok)
    check("edit an order with an older drop id keeps it paid", (200, legacy_id, "paid"),
          (s, b.get("item", {}).get("drops", [{}])[0].get("id"), b.get("item", {}).get("drops", [{}])[0].get("yarnPayment", {}).get("status")))

    # ---------------- Challan no. on delivery ----------------
    d1, d2 = [d["id"] for d in b["item"]["drops"]]
    s, b = call("PATCH", f"{L}/orders/{o['id']}/status",
                {"status": "delivered", "challans": [{"dropId": d1, "challanNo": "DC-101"}, {"dropId": d2, "challanNo": "DC-102"}]}, tok)
    check("delivered with challan nos", (200, "delivered", ["DC-101", "DC-102"]),
          (s, b["item"]["status"], [d["challanNo"] for d in b["item"]["drops"]]))
    s, b = call("PUT", f"{L}/orders/{o['id']}", {**base, "status": "delivered", "drops": [drop(pa, 2, id=d1), drop(pb, 3, id=d2)]}, tok)
    check("edit from an older app keeps the challan nos", ["DC-101", "DC-102"], [d["challanNo"] for d in b["item"]["drops"]])
    s, b = call("PUT", f"{L}/orders/{o['id']}", {**base, "status": "delivered",
                "drops": [drop(pa, 2, id=d1, challanNo="DC-201"), drop(pb, 3, id=d2, challanNo="")]}, tok)
    check("challan no. edited / cleared in the form", ["DC-201", None], [d["challanNo"] for d in b["item"]["drops"]])
    s, st = call("GET", f"{L}/statement/customer/{pa}", token=tok)
    check("challan no. on the party statement", "DC-201", st["entries"][0]["meta"]["challanNo"])
    s, b = call("PATCH", f"{L}/orders/{o['id']}/status", {"status": "in_transit"}, tok)
    check("status change without challans keeps them", "DC-201", b["item"]["drops"][0]["challanNo"])

    # ---------------- Orders are hidden, not deleted ----------------
    s, bal = call("GET", f"{L}/balances", token=tok)
    check("before hiding: party owes 100, driver 1 day", (100, 800), (bal["customer"][pa], bal["driver"][drv]))
    check("hide order", 200, call("DELETE", f"{L}/orders/{o['id']}", token=tok)[0])
    check("hidden order: not found", 404, call("GET", f"{L}/orders/{o['id']}", token=tok)[0])
    check("hidden order: can't hide twice", 404, call("DELETE", f"{L}/orders/{o['id']}", token=tok)[0])
    s, b = call("GET", f"{L}/orders", token=tok)
    check("hidden order: left out of the list and totals", ([], 0), (b["items"], b["totals"]["orders"]))
    s, bal = call("GET", f"{L}/balances", token=tok)
    check("hidden order: left out of balances; driver day freed", (0, 0), (bal["customer"].get(pa, 0), bal["driver"].get(drv, 0)))
    check("hidden order: still in the database with its drops",
          [{"n": 1, "hidden": 1, "drops": 2}],
          sql(f"SELECT COUNT(*) n, deleted_at IS NOT NULL hidden, (SELECT COUNT(*) FROM order_drops WHERE order_id = '{o['id']}') drops FROM orders WHERE id = '{o['id']}'"))
    s, b = call("POST", f"{L}/orders", {**base, "drops": [drop(pa, 1)]}, tok)
    check("next order number skips the hidden one", 2, b["item"]["orderNo"])

    # ---------------- Payments ----------------
    s, b = call("POST", f"{L}/payments", {"partyKind": "customer", "partyId": pa, "paymentDate": "2026-12-11", "amount": 30}, tok)
    pay = b["item"]["id"]
    s, bal = call("GET", f"{L}/balances", token=tok)
    check("payment counted", 20, bal["customer"][pa])
    check("hide payment", 200, call("DELETE", f"{L}/payments/{pay}", token=tok)[0])
    s, bal = call("GET", f"{L}/balances", token=tok)
    s, st = call("GET", f"{L}/statement/customer/{pa}", token=tok)
    check("hidden payment: out of balance and statement", (50, ["order"]), (bal["customer"][pa], [e["type"] for e in st["entries"]]))
    check("hidden payment: can't be edited", 404,
          call("PUT", f"{L}/payments/{pay}", {"paymentDate": "2026-12-11", "amount": 5, "method": "cash"}, tok)[0])
    check("hidden payment: still in the database", [{"n": 1}], sql(f"SELECT COUNT(*) n FROM payments WHERE id = '{pay}' AND deleted_at IS NOT NULL"))

    # ---------------- Fuel ----------------
    s, b = call("POST", f"{L}/fuel", {"fillDate": "2026-12-10", "vehicleId": veh, "bunkId": bunk, "amount": 4000}, tok)
    fid = b["item"]["id"]
    check("hide fuel", 200, call("DELETE", f"{L}/fuel/{fid}", token=tok)[0])
    s, b = call("GET", f"{L}/fuel", token=tok)
    s, bal = call("GET", f"{L}/balances", token=tok)
    s, t = call("GET", f"{L}/orders?from=2026-12-10&to=2026-12-10", token=tok)
    check("hidden fuel: out of list, bunk balance and P&L", ([], 0, 0), (b["items"], bal["bunk"].get(bunk, 0), t["totals"]["fuel"]))
    check("hidden fuel: still in the database", [{"n": 1}], sql(f"SELECT COUNT(*) n FROM fuel_entries WHERE id = '{fid}' AND deleted_at IS NOT NULL"))

    # ---------------- Contacts ----------------
    check("hide party", 200, call("DELETE", f"{L}/customers/{pa}", token=tok)[0])
    s, b = call("GET", f"{L}/customers", token=tok)
    s, sm = call("GET", f"{L}/summary", token=tok)
    s, bal = call("GET", f"{L}/balances", token=tok)
    check("hidden party: out of list, count and balances", (["Murugan Knits"], 1, None, 0),
          ([x["name"] for x in b["items"]], sm["summary"]["customers"], bal["customer"].get(pa), bal["totals"]["toReceive"]))
    check("hidden party: statement not found", 404, call("GET", f"{L}/statement/customer/{pa}", token=tok)[0])
    s, b = call("POST", f"{L}/customers", {"name": "Lakshmi Textiles", "phone": "9840000102"}, tok)
    check("adding the same number back brings it back with its history", (201, pa, "Lakshmi Textiles"), (s, b["item"]["id"], b["item"]["name"]))
    s, bal = call("GET", f"{L}/balances", token=tok)
    check("its balance is back", 50, bal["customer"][pa])
    check("still a duplicate for a visible party", 409, call("POST", f"{L}/customers", {"name": "X", "phone": "9840000102"}, tok)[0])

    check("hide driver", 200, call("DELETE", f"{L}/drivers/{drv}", token=tok)[0])
    s, b = call("GET", f"{L}/vehicles", token=tok)
    s, d = call("GET", f"{L}/drivers", token=tok)
    check("hidden driver: out of list, his vehicle is unassigned", ([], None), (d["items"], b["items"][0]["driver"]))
    s, b = call("POST", f"{L}/drivers", {"name": "Murugan K", "phone": "9840000104", "dailySalary": 900}, tok)
    check("driver added back = same record", (201, drv, 900), (s, b["item"]["id"], b["item"]["dailySalary"]))

    check("hide vehicle", 200, call("DELETE", f"{L}/vehicles/{veh}", token=tok)[0])
    check("hidden vehicle: out of list", [], call("GET", f"{L}/vehicles", token=tok)[1]["items"])
    s, b = call("POST", f"{L}/vehicles", {"number": "tn 38 ab 4321"}, tok)
    check("vehicle added back = same record", (201, veh), (s, b["item"]["id"]))

    for path, rid, name in (("bunks", bunk, "HP Bunk"), ("warehouses", wh, "Godown 1")):
        check(f"hide {path}", 200, call("DELETE", f"{L}/{path}/{rid}", token=tok)[0])
        check(f"hidden {path}: out of list", [], call("GET", f"{L}/{path}", token=tok)[1]["items"])
        s, b = call("POST", f"{L}/{path}", {"name": name}, tok)
        check(f"{path} added back = same record", (201, rid), (s, b["item"]["id"]))
    check("hidden contacts are still in the database", [{"n": 1}],
          sql(f"SELECT COUNT(*) n FROM parties WHERE id = '{pa}'"))
finally:
    call("DELETE", f"/api/admin/users/{uid}", admin=True)

print("ALL PASSED" if fails == 0 else f"{fails} FAILED")
