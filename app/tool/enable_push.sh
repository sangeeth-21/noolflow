#!/usr/bin/env bash
# Switch on Firebase push notifications (works while the app is closed).
#
# Put these two files in place first (see app/README.md → "Push notifications"):
#   app/android/app/google-services.json        (Firebase console → Android app com.noolflow.app)
#   backend/.fcm-service-account.json           (Firebase console → Service accounts → Generate new private key)
#
# Then run:  ./tool/enable_push.sh "Release notes for this version"
# It checks both files, uploads the server key as a Cloudflare secret, and
# publishes a new app version so every install starts receiving pushes.
set -euo pipefail
APP_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BACKEND_DIR="$APP_DIR/../backend"
GS="$APP_DIR/android/app/google-services.json"
SA="$BACKEND_DIR/.fcm-service-account.json"
NOTES="${1:-Instant notifications, even when the app is closed.}"

[ -f "$GS" ] || { echo "Missing $GS"; exit 1; }
[ -f "$SA" ] || { echo "Missing $SA"; exit 1; }

python3 - "$GS" "$SA" <<'EOF'
import json, sys
gs, sa = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
pkgs = [c["client_info"]["android_client_info"]["package_name"] for c in gs.get("client", [])]
if "com.noolflow.app" not in pkgs:
    sys.exit(f"google-services.json is for {pkgs}, not com.noolflow.app. Add an Android app with package com.noolflow.app in Firebase.")
for k in ("project_id", "client_email", "private_key"):
    if not sa.get(k): sys.exit(f"Service account file is missing '{k}'. Download it from Project settings → Service accounts.")
if gs["project_info"]["project_id"] != sa["project_id"]:
    sys.exit(f"The two files are from different Firebase projects: {gs['project_info']['project_id']} vs {sa['project_id']}")
print(f"OK: Firebase project {sa['project_id']}")
EOF

echo "==> Uploading FCM server key to Cloudflare (secret FCM_SERVICE_ACCOUNT)"
(cd "$BACKEND_DIR" && python3 -c 'import json,sys;print(json.dumps(json.load(open(sys.argv[1]))))' "$SA" \
  | npx wrangler secret put FCM_SERVICE_ACCOUNT)

echo "==> Publishing an app version with push enabled"
"$APP_DIR/tool/release_android.sh" "$NOTES"
