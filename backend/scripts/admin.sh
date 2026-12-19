#!/usr/bin/env bash
# Admin helper for noolflow-api. There is no public sign-up: create users here.
#
# Needs the admin key, either in $NOOLFLOW_ADMIN_KEY or in backend/.admin.env
# (ADMIN_KEY=...). Set API with $NOOLFLOW_API (defaults to production).
#
#   ./scripts/admin.sh create-user <mobile> "<name>" '<password>'
#   ./scripts/admin.sh list-users
#   ./scripts/admin.sh reset-password <user-id> '<new password>'
#   ./scripts/admin.sh disable-user <user-id>     |  enable-user <user-id>
#   ./scripts/admin.sh delete-user <user-id>
#   ./scripts/admin.sh list-releases
#   ./scripts/admin.sh disable-release <release-id>
#   ./scripts/admin.sh notify "<title>" "<message>" [mobile]   # pop-up on devices (all, or one user)
#   ./scripts/admin.sh list-notifications
set -euo pipefail
cd "$(dirname "$0")/.."

API="${NOOLFLOW_API:-https://noolflow-api.tamizhanskgaming.workers.dev}"
if [ -z "${NOOLFLOW_ADMIN_KEY:-}" ] && [ -f .admin.env ]; then
  NOOLFLOW_ADMIN_KEY="$(grep '^ADMIN_KEY=' .admin.env | cut -d= -f2-)"
fi
: "${NOOLFLOW_ADMIN_KEY:?Set NOOLFLOW_ADMIN_KEY or create backend/.admin.env}"

json() { python3 -c 'import json,sys;a=sys.argv[1:];print(json.dumps({k:(json.loads(v) if v in("true","false") else v) for k,v in zip(a[::2],a[1::2])}))' "$@"; }
call() { # method path [json]
  curl -sS -X "$1" "$API$2" -H "X-Admin-Key: $NOOLFLOW_ADMIN_KEY" -H 'Content-Type: application/json' ${3:+--data-binary "$3"}
  echo
}

cmd="${1:-help}"; shift || true
case "$cmd" in
  create-user)     call POST  /api/admin/users "$(json phone "$1" name "$2" password "$3")" ;;
  list-users)      call GET   /api/admin/users ;;
  reset-password)  call PATCH "/api/admin/users/$1" "$(json password "$2")" ;;
  disable-user)    call PATCH "/api/admin/users/$1" '{"isActive":false}' ;;
  enable-user)     call PATCH "/api/admin/users/$1" '{"isActive":true}' ;;
  delete-user)     call DELETE "/api/admin/users/$1" ;;
  list-releases)   call GET   /api/admin/releases ;;
  disable-release) call PATCH "/api/admin/releases/$1" '{"isActive":false}' ;;
  notify)          if [ -n "${3:-}" ]; then call POST /api/admin/notifications "$(json title "$1" body "$2" phone "$3")";
                   else call POST /api/admin/notifications "$(json title "$1" body "$2")"; fi ;;
  list-notifications) call GET /api/admin/notifications ;;
  *) sed -n '2,17p' "$0"; exit 1 ;;
esac
