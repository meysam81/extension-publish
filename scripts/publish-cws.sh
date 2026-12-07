#!/usr/bin/env bash
# Uploads a package to an existing Chrome Web Store item through API V2 and,
# when PUBLISH=true, submits it for review. The API cannot create an item or
# edit its listing: the first upload and every listing change are manual.
#
# Usage: publish-cws.sh <package.zip | package.crx>
# Env:   GOOGLE_CLIENT_ID GOOGLE_CLIENT_SECRET GOOGLE_REFRESH_TOKEN
#        CHROME_PUBLISHER_ID CHROME_EXTENSION_ID
#        PUBLISH=true submits for review after the upload; otherwise upload only.
# Needs: curl, jq.
set -euo pipefail

pkg=${1:?usage: publish-cws.sh <package>}
if [ ! -f "$pkg" ]; then
  echo "::error::package not found: $pkg" >&2
  exit 1
fi
for v in GOOGLE_CLIENT_ID GOOGLE_CLIENT_SECRET GOOGLE_REFRESH_TOKEN CHROME_PUBLISHER_ID CHROME_EXTENSION_ID; do
  if [ -z "${!v:-}" ]; then
    echo "::error::$v is not set" >&2
    exit 1
  fi
done

# The overrides exist for test/run.sh only.
api=${CWS_API:-https://chromewebstore.googleapis.com}
token_url=${GOOGLE_TOKEN_URL:-https://oauth2.googleapis.com/token}
poll=${POLL_SECONDS:-10}
item="publishers/${CHROME_PUBLISHER_ID}/items/${CHROME_EXTENSION_ID}"
body=$(mktemp)
trap 'rm -f "$body"' EXIT

# call <what> <curl args...>: the response body on stdout; on an HTTP error the
# body (Google's error message) goes to the log before failing.
call() {
  local what=$1
  shift
  : >"$body"
  if ! curl -sS --fail-with-body -o "$body" "$@"; then
    echo "::error::$what failed: $(cat "$body")" >&2
    exit 1
  fi
  cat "$body"
}

token=$(call "OAuth token refresh" "$token_url" \
  --data-urlencode client_id="$GOOGLE_CLIENT_ID" \
  --data-urlencode client_secret="$GOOGLE_CLIENT_SECRET" \
  --data-urlencode refresh_token="$GOOGLE_REFRESH_TOKEN" \
  -d grant_type=refresh_token | jq -r '.access_token // empty')
if [ -z "$token" ]; then
  echo "::error::OAuth token refresh returned no access_token" >&2
  exit 1
fi
if [ -n "${GITHUB_ACTIONS:-}" ]; then
  echo "::add-mask::$token"
fi
auth=(-H "Authorization: Bearer $token")

# A CRX needs these headers, or the store treats it as a ZIP and rejects it
# (Verified CRX Uploads).
crx=()
case $pkg in
  *.crx) crx=(-H "X-Goog-Upload-Protocol: raw" -H "X-Goog-Upload-File-Name: $(basename "$pkg")") ;;
esac
upload=$(call "Upload" "${auth[@]}" "${crx[@]}" -X POST \
  -H "Content-Type: application/octet-stream" \
  --data-binary "@$pkg" "$api/upload/v2/$item:upload")
state=$(jq -r .uploadState <<<"$upload")
# Large packages finish asynchronously: poll for up to five minutes.
for _ in $(seq 30); do
  case $state in IN_PROGRESS | UPLOAD_IN_PROGRESS) ;; *) break ;; esac
  sleep "$poll"
  state=$(call "Upload status" "${auth[@]}" "$api/v2/$item:fetchStatus" |
    jq -r .lastAsyncUploadState)
done
if [ "$state" != SUCCEEDED ]; then
  echo "::error::Chrome Web Store upload ended in state $state: $upload" >&2
  exit 1
fi
echo "Uploaded version $(jq -r '.crxVersion // "?"' <<<"$upload") to $CHROME_EXTENSION_ID"

if [ "${PUBLISH:-false}" != true ]; then
  echo "Not submitted: PUBLISH is not true."
  exit 0
fi
publish=$(call "Publish" "${auth[@]}" -X POST \
  -H "Content-Type: application/json" -d '{}' "$api/v2/$item:publish")
state=$(jq -r '.state // "none"' <<<"$publish")
case $state in
  PENDING_REVIEW | STAGED | PUBLISHED | PUBLISHED_TO_TESTERS) ;;
  *)
    echo "::error::Chrome Web Store publish ended in state $state: $(jq -c . <<<"$publish")" >&2
    exit 1
    ;;
esac
warnings=$(jq -c '.warningInfo.warnings // [] | select(length > 0)' <<<"$publish")
if [ -n "$warnings" ]; then
  echo "::warning::Chrome Web Store warnings: $warnings"
fi
echo "Submitted for review, state: $state"
