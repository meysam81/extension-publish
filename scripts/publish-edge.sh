#!/usr/bin/env bash
# Uploads a package to an existing Microsoft Edge Add-ons product through the
# Edge Add-ons API v1.1 and, when PUBLISH=true, submits it for certification.
# The API cannot create a product: the first upload is manual.
#
# Usage: publish-edge.sh <package.zip>
# Env:   EDGE_CLIENT_ID EDGE_API_KEY EDGE_PRODUCT_ID
#        EDGE_NOTES, notes for the certification team (default names TAG).
#        PUBLISH=true submits after the upload; otherwise upload only.
# Needs: curl, jq.
set -euo pipefail

pkg=${1:?usage: publish-edge.sh <package>}
if [ ! -f "$pkg" ]; then
  echo "::error::package not found: $pkg" >&2
  exit 1
fi
for v in EDGE_CLIENT_ID EDGE_API_KEY EDGE_PRODUCT_ID; do
  if [ -z "${!v:-}" ]; then
    echo "::error::$v is not set" >&2
    exit 1
  fi
done

# The overrides exist for test/run.sh only.
api=${EDGE_API:-https://api.addons.microsoftedge.microsoft.com}/v1/products/${EDGE_PRODUCT_ID}
poll=${POLL_SECONDS:-10}
auth=(-H "Authorization: ApiKey $EDGE_API_KEY" -H "X-ClientID: $EDGE_CLIENT_ID")
body=$(mktemp)
headers=$(mktemp)
trap 'rm -f "$body" "$headers"' EXIT

# call <what> <curl args...>: the response lands in $body and $headers; on an
# HTTP error the body (Microsoft's error message) goes to the log before
# failing.
call() {
  local what=$1
  shift
  : >"$body"
  if ! curl -sS --fail-with-body -D "$headers" -o "$body" "${auth[@]}" "$@"; then
    echo "::error::$what failed: $(cat "$body")" >&2
    exit 1
  fi
}

# operation <what>: the id of the operation the last call started, the last
# path segment of its Location header.
operation() {
  local location
  location=$(awk 'tolower($1) == "location:" { print $2 }' "$headers" |
    tr -d '\r' | tail -n 1)
  if [ -z "$location" ]; then
    echo "::error::$1 returned no operation id" >&2
    exit 1
  fi
  echo "${location##*/}"
}

# wait_for <what> <operation status url>: Microsoft works asynchronously.
# Poll for up to five minutes; anything but Succeeded fails with the message.
wait_for() {
  local what=$1 url=$2 status=InProgress
  for _ in $(seq 30); do
    call "$what status" "$url"
    status=$(jq -r .status "$body")
    [ "$status" = InProgress ] || break
    sleep "$poll"
  done
  if [ "$status" != Succeeded ]; then
    echo "::error::$what ended in state $status: $(jq -c '{errorCode, message, errors}' "$body")" >&2
    exit 1
  fi
}

call "Upload" -X POST -H "Content-Type: application/zip" \
  --data-binary "@$pkg" "$api/submissions/draft/package"
op=$(operation Upload)
wait_for "Upload" "$api/submissions/draft/package/operations/$op"
echo "Uploaded $pkg to Edge product $EDGE_PRODUCT_ID"

if [ "${PUBLISH:-false}" != true ]; then
  echo "Not submitted: PUBLISH is not true."
  exit 0
fi
notes=${EDGE_NOTES:-"${TAG:-This release}: the same package as the Chrome Web Store item."}
call "Publish" -X POST -H "Content-Type: application/json" \
  -d "$(jq -n --arg notes "$notes" '{notes: $notes}')" "$api/submissions"
op=$(operation Publish)
wait_for "Publish" "$api/submissions/operations/$op"
echo "Submitted for certification."
