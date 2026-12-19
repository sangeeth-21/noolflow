#!/usr/bin/env python3
"""Admin console API: authenticator (TOTP) sign-in, stats, user detail, sign out devices, backups (create/list/download/delete).

  python3 scripts/admin-test.py                        # local (key from .dev.vars)
  python3 scripts/admin-test.py https://...workers.dev  # production (key from .admin.env)
"""
import json, os, secrets, sys, time, urllib.request, urllib.error

BASE = sys.argv[1] if len(sys.argv) > 1 else "http://localhost:8787"
HERE = os.path.dirname(os.path.abspath(__file__))
keyfile = os.path.join(HERE, "..", ".dev.vars" if BASE.startswith("http://localhost") else ".admin.env")
KEY = os.environ.get("NOOLFLOW_ADMIN_KEY") or next(l.split("=", 1)[1].strip() for l in open(keyfile) if l.startswith("ADMIN_KEY="))
TOTP = next((l.split("=", 1)[1].strip() for l in open(keyfile) if l.startswith("ADMIN_TOTP_SECRET=")), None)
PASS = "Str0ngPassw0rd"
fails = 0


def call(method, path, body=None, token=None, admin=False):
    for _ in range(20):
        req = urllib.request.Request(BASE + path, method=method, data=json.dumps(body).encode() if body is not None else None)
        req.add_header("Content-Type", "application/json")
        req.add_header("User-Agent", "noolflow-admin-test/1.0")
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





def raw(path):
    req = urllib.request.Request(BASE + path, headers={"X-Admin-Key": KEY, "User-Agent": "noolflow-admin-test/1.0"})
    with urllib.request.urlopen(req) as r:
        return r.status, r.headers, r.read().decode()


def totp(secret, step):
    import base64, hashlib, hmac, struct
    mac = hmac.new(base64.b32decode(secret), struct.pack(">Q", step), hashlib.sha1).digest()
    o = mac[-1] & 15
    return f"{(struct.unpack('>I', mac[o:o + 4])[0] & 0x7fffffff) % 1000000:06d}"


# --- authenticator sign-in (console)
if TOTP:
    step = int(time.time() // 30)
    wrong = next(c for c in ("000000", "111111", "222222") if c not in {totp(TOTP, step + d) for d in (-1, 0, 1)})
    check("wrong code -> 401", 401, call("POST", "/api/admin-auth/login", {"code": wrong})[0])
    s, lg = call("POST", "/api/admin-auth/login", {"code": totp(TOTP, step)})
    if s == 401:  # this step was already used (e.g. someone just signed in); use the next one
        time.sleep(31 - time.time() % 30); step += 1
        s, lg = call("POST", "/api/admin-auth/login", {"code": totp(TOTP, step)})
    check("right code -> token", True, s == 200 and bool(lg.get("token")))
    tok = lg.get("token")
    def bearer(path):
        req = urllib.request.Request(BASE + path, headers={"Authorization": f"Bearer {tok}", "User-Agent": "noolflow-admin-test/1.0"})
        try:
            with urllib.request.urlopen(req) as r: return r.status
        except urllib.error.HTTPError as e: return e.code
    check("console token opens stats", 200, bearer("/api/admin/stats"))
    check("same code can't be used again", 401, call("POST", "/api/admin-auth/login", {"code": totp(TOTP, step)})[0])
    check("older code rejected", 401, call("POST", "/api/admin-auth/login", {"code": totp(TOTP, step - 1)})[0])
    call("POST", "/api/admin-auth/logout", token=tok)
    check("token rejected after sign out", 401, bearer("/api/admin/stats"))
    check("made-up token rejected", 401, call("GET", "/api/admin/stats", token="x" * 43)[0])
else:
    print("SKIP  authenticator sign-in (no ADMIN_TOTP_SECRET in key file)")

# --- admin key (scripts)
check("stats without key -> 401", 401, call("GET", "/api/admin/stats")[0])
s, st = call("GET", "/api/admin/stats", admin=True)
check("stats -> 200", 200, s)
check("stats has totals/users/perDay/versions/database", True, all(k in st for k in ("totals", "users", "perDay", "versions", "database")))
check("stats lists tables with row counts", True, any(t["name"] == "users" and t["rows"] >= 1 for t in st["database"]["tables"]))

# --- user detail + sign out devices
phone = "9" + "".join(secrets.choice("0123456789") for _ in range(9))
s, b = call("POST", "/api/admin/users", {"phone": phone, "name": "Admin Tester", "password": PASS}, admin=True); assert s == 201, b
uid = b["user"]["id"]
try:
    s, lg = call("POST", "/api/auth/login", {"phone": phone, "password": PASS}); assert s == 200, lg
    s, d = call("GET", f"/api/admin/users/{uid}", admin=True)
    check("user detail -> 200", 200, s)
    check("user detail shows 1 device", 1, len(d["sessions"]))
    check("user detail counts orders", 0, d["counts"]["orders"])
    s, st2 = call("GET", "/api/admin/stats", admin=True)
    check("new user appears in stats", True, any(u["id"] == uid and u["sessions"] == 1 for u in st2["users"]))
    s, so = call("POST", f"/api/admin/users/{uid}/signout", admin=True)
    check("sign out devices", (200, 1), (s, so.get("signedOut")))
    check("old token rejected after sign out", 401, call("GET", "/api/ledger/orders", token=lg["accessToken"])[0])
    check("detail of unknown user -> 404", 404, call("GET", "/api/admin/users/00000000-0000-0000-0000-000000000000", admin=True)[0])

    # --- backups
    s, bk = call("POST", "/api/admin/backups", admin=True)
    check("back up now -> 201", 201, s)
    key = bk["backup"]["key"]; name = key.split("/", 1)[1]
    check("backup is manual with rows", True, bk["backup"]["kind"] == "manual" and bk["backup"]["rows"] > 0)
    s, ls = call("GET", "/api/admin/backups", admin=True)
    check("backup is listed first", key, ls["backups"][0]["key"])
    s, hd, dump = raw(f"/api/admin/backups/{name}/download")
    check("download -> 200 as attachment", True, s == 200 and "attachment" in hd.get("Content-Disposition", ""))
    check("dump has schema and data", True, "CREATE TABLE" in dump and "INSERT INTO" in dump and phone[-6:] in dump)
    check("bad backup name -> 400/404", True, call("GET", "/api/admin/backups/..%2Fx/download", admin=True)[0] in (400, 404))
    check("delete backup", 200, call("DELETE", f"/api/admin/backups/{name}", admin=True)[0])
    s, ls = call("GET", "/api/admin/backups", admin=True)
    check("deleted backup gone", False, any(b["key"] == key for b in ls["backups"]))
finally:
    s, _ = call("DELETE", f"/api/admin/users/{uid}", admin=True)
    check("delete user (takes a backup first)", 200, s)
    s, ls = call("GET", "/api/admin/backups", admin=True)
    pre = [b for b in ls["backups"] if b["kind"] == "before-delete"]
    check("before-delete backup exists", True, bool(pre))
    if pre: call("DELETE", f"/api/admin/backups/{pre[0]['key'].split('/', 1)[1]}", admin=True)  # tidy up test backup

# --- admin page served with strict CSP
req = urllib.request.Request(BASE + "/admin/", headers={"User-Agent": "noolflow-admin-test/1.0"})
with urllib.request.urlopen(req) as r:
    html = r.read().decode()
    check("admin page served", True, r.status == 200 and "admin.js" in html)
    check("admin page has CSP", True, "default-src 'none'" in (r.headers.get("Content-Security-Policy") or ""))

print("\nALL PASSED" if not fails else f"\n{fails} FAILED")
sys.exit(1 if fails else 0)
