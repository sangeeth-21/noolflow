#!/usr/bin/env bash
# Publish a new Android release. Every installed app picks it up through in-app update.
#
#   ./tool/release_android.sh "What's new in this release"            # bump patch + build, publish
#   ./tool/release_android.sh "Critical fix" --mandatory              # users must update to continue
#   ./tool/release_android.sh "Notes" --no-bump                       # publish the current pubspec version
#
# Steps: bump version in pubspec.yaml -> build signed release APK -> upload to
# Cloudflare R2 (noolflow-releases) -> register it with the API (admin key).
set -euo pipefail
APP_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BACKEND_DIR="$APP_DIR/../backend"
API="${NOOLFLOW_API:-https://noolflow-api.tamizhanskgaming.workers.dev}"
BUCKET="noolflow-releases"

NOTES=""; MANDATORY=false; BUMP=true
for arg in "$@"; do
  case "$arg" in
    --mandatory) MANDATORY=true ;;
    --no-bump)   BUMP=false ;;
    -h|--help)   sed -n '2,9p' "$0"; exit 0 ;;
    *)           NOTES="$arg" ;;
  esac
done
[ -n "$NOTES" ] || { echo "Release notes are required. Usage: $0 \"What's new\" [--mandatory] [--no-bump]"; exit 1; }

# --- Preconditions ---
[ -f "$APP_DIR/android/key.properties" ] || { echo "Missing android/key.properties: refusing to publish a debug-signed build."; exit 1; }
if [ -z "${NOOLFLOW_ADMIN_KEY:-}" ]; then
  [ -f "$BACKEND_DIR/.admin.env" ] || { echo "Missing admin key: set NOOLFLOW_ADMIN_KEY or create backend/.admin.env"; exit 1; }
  NOOLFLOW_ADMIN_KEY="$(grep '^ADMIN_KEY=' "$BACKEND_DIR/.admin.env" | cut -d= -f2-)"
fi

cd "$APP_DIR"
CURRENT="$(grep -E '^version:' pubspec.yaml | awk '{print $2}')"
VERSION="${CURRENT%%+*}"; BUILD="${CURRENT##*+}"

# The new build number must beat what's already published.
PUBLISHED="$(curl -fsS "$API/api/app/latest?platform=android&build=0" | python3 -c 'import json,sys;l=json.load(sys.stdin).get("latest");print(l["build"] if l else 0)')"

if $BUMP; then
  IFS=. read -r MA MI PA <<< "$VERSION"
  VERSION="$MA.$MI.$((PA + 1))"
  BUILD=$(( (BUILD > PUBLISHED ? BUILD : PUBLISHED) + 1 ))
  sed -i.bak -E "s/^version: .*/version: $VERSION+$BUILD/" pubspec.yaml && rm -f pubspec.yaml.bak
fi
if [ "$BUILD" -le "$PUBLISHED" ]; then
  echo "Build $BUILD is not newer than the published build $PUBLISHED. Bump the version in pubspec.yaml."; exit 1
fi
echo "==> Releasing $VERSION (build $BUILD)$($MANDATORY && echo ' [mandatory]')"

# --- Build ---
flutter build apk --release
APK="$APP_DIR/build/app/outputs/flutter-apk/app-release.apk"
SHA="$(shasum -a 256 "$APK" | awk '{print $1}')"
SIZE="$(wc -c < "$APK" | tr -d ' ')"
KEY="android/noolflow-$VERSION-$BUILD.apk"
echo "==> Built $(( SIZE / 1024 / 1024 )) MB, sha256 $SHA"

# --- Upload to R2 ---
(cd "$BACKEND_DIR" && npx wrangler r2 object put "$BUCKET/$KEY" --file "$APK" \
   --content-type application/vnd.android.package-archive --remote)

# --- Register the release ---
BODY="$(python3 -c 'import json,sys;print(json.dumps({"platform":"android","version":sys.argv[1],"build":int(sys.argv[2]),"notes":sys.argv[3],"mandatory":sys.argv[4]=="true","objectKey":sys.argv[5],"sha256":sys.argv[6]}))' \
  "$VERSION" "$BUILD" "$NOTES" "$MANDATORY" "$KEY" "$SHA")"
RESP="$(curl -sS -w '\n%{http_code}' -X POST "$API/api/admin/releases" \
  -H "X-Admin-Key: $NOOLFLOW_ADMIN_KEY" -H 'Content-Type: application/json' --data-binary "$BODY")"
CODE="$(echo "$RESP" | tail -1)"
echo "$RESP" | sed '$d'
[ "$CODE" = "201" ] || { echo "Registering the release failed (HTTP $CODE)"; exit 1; }

echo "==> Published $VERSION ($BUILD). Installed apps will offer the update on next launch."
echo "    APK: $APK"
