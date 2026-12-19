#!/usr/bin/env bash
# End-to-end test of the API. Creates a throwaway user and deletes it at the end.
#   ./scripts/smoke-test.sh                       # local (wrangler dev), key from .dev.vars
#   ./scripts/smoke-test.sh https://...workers.dev  # production, key from .admin.env
set -u
cd "$(dirname "$0")/.."
BASE="${1:-http://localhost:8787}"
if [ -n "${NOOLFLOW_ADMIN_KEY:-}" ]; then KEY="$NOOLFLOW_ADMIN_KEY"
elif [ "$BASE" = "http://localhost:8787" ]; then KEY="$(grep '^ADMIN_KEY=' .dev.vars | cut -d= -f2-)"
else KEY="$(grep '^ADMIN_KEY=' .admin.env | cut -d= -f2-)"; fi

DIGITS="9$(python3 -c 'import secrets;print("".join(secrets.choice("0123456789") for _ in range(9)))')"
PHONE_FMT="${DIGITS:0:5} ${DIGITS:5}"   # "98765 43210" style, should be normalised
PASS='Str0ngPassw0rd'; NEWPASS='Newer0Passw0rd'
BODY_FILE="$(mktemp)"; fail=0

check() { if [ "$2" = "$3" ]; then echo "PASS  $1 ($3)"; else echo "FAIL  $1 expected $2 got $3: $(cat "$BODY_FILE")"; fail=1; fi; }
req() { curl -s -o "$BODY_FILE" -w '%{http_code}' "$@"; }
post() { local u="$1" d="$2"; shift 2; req -X POST "$u" -H 'Content-Type: application/json' --data-binary "$d" "$@"; }
field() { python3 -c 'import json,sys
v=json.load(open(sys.argv[1]))
for k in sys.argv[2].split("."): v=v[int(k)] if k.isdigit() else v[k]
print(str(v).lower() if isinstance(v,bool) else v)' "$BODY_FILE" "$1"; }
body() { python3 -c 'import json,sys;a=sys.argv[1:];print(json.dumps(dict(zip(a[::2],a[1::2]))))' "$@"; }
# Login is rate-limited (10/min per IP). When the limiter says 429, wait and retry
# so back-to-back test runs don't fail for the wrong reason.
login() {
  local code
  for _ in $(seq 1 20); do
    code="$(post "$BASE/api/auth/login" "$(body phone "$1" password "$2")")"
    [ "$code" != "429" ] && { echo "$code"; return; }
    sleep 5
  done
  echo "$code"
}

check "health"                 200 "$(req "$BASE/health")"
check "public signup removed"  404 "$(post "$BASE/api/auth/register" '{}')"
check "admin without key"      401 "$(post "$BASE/api/admin/users" "$(body phone "$DIGITS" name T password "$PASS")")"
check "admin wrong key"        401 "$(post "$BASE/api/admin/users" "$(body phone "$DIGITS" name T password "$PASS")" -H 'X-Admin-Key: nope')"
check "admin weak password"    400 "$(post "$BASE/api/admin/users" "$(body phone "$DIGITS" name T password weak)" -H "X-Admin-Key: $KEY")"
check "admin create user"      201 "$(post "$BASE/api/admin/users" "$(body phone "$DIGITS" name 'Test User' password "$PASS")" -H "X-Admin-Key: $KEY")"
USER_ID="$(field user.id)"; check "phone normalised" "+91$DIGITS" "$(field user.phone)"
check "admin duplicate phone"  409 "$(post "$BASE/api/admin/users" "$(body phone "+91$DIGITS" name T password "$PASS")" -H "X-Admin-Key: $KEY")"

check "invalid phone"          400 "$(login 12345x "$PASS" A)"
check "wrong password"         401 "$(login "$DIGITS" Wrong123abc A)"
check "unknown number"         401 "$(login 9000000001 "$PASS" A)"
check "login device A"         200 "$(login "$PHONE_FMT" "$PASS" 'Phone A')"
A_ACCESS="$(field accessToken)"; A_REFRESH="$(field refreshToken)"; A_SID="$(field sessionId)"
check "login device B"         200 "$(login "+91$DIGITS" "$PASS" 'Phone B')"
B_ACCESS="$(field accessToken)"

check "me (no token)"          401 "$(req "$BASE/api/auth/me")"
check "me"                     200 "$(req "$BASE/api/auth/me" -H "Authorization: Bearer $A_ACCESS")"
check "sessions list"          200 "$(req "$BASE/api/auth/sessions" -H "Authorization: Bearer $A_ACCESS")"
check "two sessions"           2   "$(python3 -c 'import json,sys;print(len(json.load(open(sys.argv[1]))["sessions"]))' "$BODY_FILE")"

T0="$(python3 -c 'import time;print(int(time.time())-5)')"
check "notify everyone"        201 "$(post "$BASE/api/admin/notifications" "$(body title 'Smoke broadcast' body 'Hello all')" -H "X-Admin-Key: $KEY")"
BCAST_ID="$(field notification.id)"
check "notify one user"        201 "$(post "$BASE/api/admin/notifications" "$(body title 'Smoke personal' body 'Hello you' phone "$DIGITS")" -H "X-Admin-Key: $KEY")"
PERS_ID="$(field notification.id)"
check "notify unknown user"    404 "$(post "$BASE/api/admin/notifications" "$(body title T body B phone 9000000001)" -H "X-Admin-Key: $KEY")"
check "feed (signed out)"      200 "$(req "$BASE/api/notifications?since=$T0")"
check "signed out: broadcast only" "true false" "$(python3 -c 'import json,sys;ids=[n["id"] for n in json.load(open(sys.argv[1]))["notifications"]];print(str(sys.argv[2] in ids).lower(),str(sys.argv[3] in ids).lower())' "$BODY_FILE" "$BCAST_ID" "$PERS_ID")"
check "feed (signed in)"       200 "$(req "$BASE/api/notifications?since=$T0" -H "Authorization: Bearer $A_ACCESS")"
check "signed in: both"        "true true" "$(python3 -c 'import json,sys;ids=[n["id"] for n in json.load(open(sys.argv[1]))["notifications"]];print(str(sys.argv[2] in ids).lower(),str(sys.argv[3] in ids).lower())' "$BODY_FILE" "$BCAST_ID" "$PERS_ID")"
check "delete broadcast"       200 "$(req -X DELETE "$BASE/api/admin/notifications/$BCAST_ID" -H "X-Admin-Key: $KEY")"

FAKE_TOKEN="smoke-$(python3 -c 'import secrets;print(secrets.token_hex(24))')"
check "push register (signed out)" 200 "$(post "$BASE/api/push/register" "$(body token "$FAKE_TOKEN" platform android)")"
check "push not linked"        false "$(field linked)"
check "push register (signed in)" 200 "$(post "$BASE/api/push/register" "$(body token "$FAKE_TOKEN" platform android)" -H "Authorization: Bearer $A_ACCESS")"
check "push linked to session" true "$(field linked)"
check "push register invalid"  400 "$(post "$BASE/api/push/register" "$(body token short platform android)")"

check "refresh"                200 "$(post "$BASE/api/auth/refresh" "$(body refreshToken "$A_REFRESH")")"
check "refresh keeps session"  "$A_SID" "$(field sessionId)"
A_ACCESS="$(field accessToken)"; A_REFRESH2="$(field refreshToken)"
check "old refresh reuse"      401 "$(post "$BASE/api/auth/refresh" "$(body refreshToken "$A_REFRESH")")"

check "revoke other devices"   200 "$(post "$BASE/api/auth/sessions/revoke-others" '{}' -H "Authorization: Bearer $A_ACCESS")"
check "device B signed out"    401 "$(req "$BASE/api/auth/me" -H "Authorization: Bearer $B_ACCESS")"

check "change pw wrong current" 400 "$(post "$BASE/api/auth/change-password" "$(body currentPassword nope newPassword "$NEWPASS")" -H "Authorization: Bearer $A_ACCESS")"
check "change password"        200 "$(post "$BASE/api/auth/change-password" "$(body currentPassword "$PASS" newPassword "$NEWPASS")" -H "Authorization: Bearer $A_ACCESS")"
check "old password rejected"  401 "$(login "$DIGITS" "$PASS" A)"
check "new password works"     200 "$(login "$DIGITS" "$NEWPASS" 'Phone C')"
C_ACCESS="$(field accessToken)"

# ---------- Ledger (customers / suppliers / drivers / vehicles) ----------
AUTH=(-H "Authorization: Bearer $C_ACCESS")
L="$BASE/api/ledger"
patchj() { local u="$1" d="$2"; shift 2; req -X PATCH "$u" -H 'Content-Type: application/json' --data-binary "$d" "$@"; }
count() { python3 -c 'import json,sys;print(len(json.load(open(sys.argv[1]))["items"]))' "$BODY_FILE"; }

check "ledger needs login"     401 "$(req "$L/customers")"
check "add customer"           201 "$(post "$L/customers" '{"name":"Ravi Traders","phone":"98400 11111","address":"12 Anna Salai, Chennai"}' "${AUTH[@]}")"
CUST_ID="$(field item.id)"; check "customer phone normalised" "+919840011111" "$(field item.phone)"
check "customer missing name"  400 "$(post "$L/customers" '{"name":"","phone":"9840011112"}' "${AUTH[@]}")"
check "customer bad phone"     400 "$(post "$L/customers" '{"name":"X","phone":"12ab"}' "${AUTH[@]}")"
check "duplicate customer"     409 "$(post "$L/customers" '{"name":"Dup","phone":"+919840011111"}' "${AUTH[@]}")"
check "same phone as supplier" 201 "$(post "$L/suppliers" '{"name":"Ravi Traders","phone":"9840011111"}' "${AUTH[@]}")"
SUP_ID="$(field item.id)"
check "rename keeps address"   200 "$(patchj "$L/customers/$CUST_ID" '{"name":"Ravi Traders Pvt Ltd"}' "${AUTH[@]}")"
check "address kept"           "12 Anna Salai, Chennai" "$(field item.address)"
check "clear address"          200 "$(patchj "$L/customers/$CUST_ID" '{"address":""}' "${AUTH[@]}")"
check "address cleared"        None "$(field item.address)"
check "search customers"       200 "$(req "$L/customers?q=ravi" "${AUTH[@]}")"
check "search finds 1"         1 "$(count)"
check "search 100% safe"       200 "$(req "$L/customers?q=%25" "${AUTH[@]}")"
check "wildcard not special"   0 "$(count)"

check "add driver"             201 "$(post "$L/drivers" '{"name":"Murugan","phone":"9876500001","licenseNo":"tn0120190001234"}' "${AUTH[@]}")"
DRV_ID="$(field item.id)"; check "licence upper-cased" "TN0120190001234" "$(field item.licenseNo)"
check "add vehicle"            201 "$(post "$L/vehicles" "$(body number tn01ab1234 type Truck capacity '10 tons' driverId "$DRV_ID")" "${AUTH[@]}")"
VEH_ID="$(field item.id)"; check "vehicle number formatted" "TN 01 AB 1234" "$(field item.number)"
check "vehicle shows driver"   "Murugan" "$(field item.driver.name)"
check "duplicate vehicle"      409 "$(post "$L/vehicles" '{"number":"TN-01-AB-1234"}' "${AUTH[@]}")"
check "unassign driver"        200 "$(patchj "$L/vehicles/$VEH_ID" '{"driverId":null}' "${AUTH[@]}")"
check "driver unassigned"      None "$(field item.driver)"
check "type kept on patch"     Truck "$(field item.type)"
check "reassign driver"        200 "$(patchj "$L/vehicles/$VEH_ID" "$(body driverId "$DRV_ID")" "${AUTH[@]}")"
check "summary"                200 "$(req "$L/summary" "${AUTH[@]}")"
check "summary counts"         "1 1 1 1" "$(python3 -c 'import json,sys;s=json.load(open(sys.argv[1]))["summary"];print(s["customers"],s["suppliers"],s["drivers"],s["vehicles"])' "$BODY_FILE")"

# A second user must not see or touch the first user's records.
DIGITS2="9$(python3 -c 'import secrets;print("".join(secrets.choice("0123456789") for _ in range(9)))')"
check "admin create user 2"    201 "$(post "$BASE/api/admin/users" "$(body phone "$DIGITS2" name 'Other User' password "$PASS")" -H "X-Admin-Key: $KEY")"
USER2_ID="$(field user.id)"
check "login user 2"           200 "$(login "$DIGITS2" "$PASS" 'Phone X')"
AUTH2=(-H "Authorization: Bearer $(field accessToken)")
check "user 2 sees no customers" 200 "$(req "$L/customers" "${AUTH2[@]}")"
check "user 2 list empty"      0 "$(count)"
check "user 2 can't edit"      404 "$(patchj "$L/customers/$CUST_ID" '{"name":"hacked"}' "${AUTH2[@]}")"
check "user 2 can't delete"    404 "$(req -X DELETE "$L/vehicles/$VEH_ID" "${AUTH2[@]}")"
check "user 2 can't use driver" 400 "$(post "$L/vehicles" "$(body number KA05MN4321 driverId "$DRV_ID")" "${AUTH2[@]}")"
check "user 2 same customer ok" 201 "$(post "$L/customers" '{"name":"Ravi","phone":"9840011111"}' "${AUTH2[@]}")"
check "delete user 2"          200 "$(req -X DELETE "$BASE/api/admin/users/$USER2_ID" -H "X-Admin-Key: $KEY")"

check "delete driver"          200 "$(req -X DELETE "$L/drivers/$DRV_ID" "${AUTH[@]}")"
check "vehicle survives, unassigned" None "$(req "$L/vehicles" "${AUTH[@]}" >/dev/null; field items.0.driver)"
check "delete customer"        200 "$(req -X DELETE "$L/customers/$CUST_ID" "${AUTH[@]}")"
check "delete again 404"       404 "$(req -X DELETE "$L/customers/$CUST_ID" "${AUTH[@]}")"
check "delete supplier"        200 "$(req -X DELETE "$L/suppliers/$SUP_ID" "${AUTH[@]}")"


check "logout"                 200 "$(post "$BASE/api/auth/logout" '{}' -H "Authorization: Bearer $A_ACCESS")"
check "me after logout"        401 "$(req "$BASE/api/auth/me" -H "Authorization: Bearer $A_ACCESS")"
check "refresh after logout"   401 "$(post "$BASE/api/auth/refresh" "$(body refreshToken "$A_REFRESH2")")"

check "update check"           200 "$(req "$BASE/api/app/latest?platform=android&build=0")"
check "update bad platform"    400 "$(req "$BASE/api/app/latest?platform=nokia&build=0")"
check "download missing"       404 "$(req "$BASE/api/app/download/does-not-exist")"

check "admin delete user"      200 "$(req -X DELETE "$BASE/api/admin/users/$USER_ID" -H "X-Admin-Key: $KEY")"
check "404"                    404 "$(req "$BASE/nope")"

rm -f "$BODY_FILE"
[ $fail = 0 ] && echo "ALL PASSED" || echo "SOME FAILED"
exit $fail
