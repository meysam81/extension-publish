#!/usr/bin/env bash
# Tests for scripts/: the store clients against test/stub_server.py, and
# package.sh with real zip and crxpack. Needs curl, jq, python3, zip, unzip,
# openssl, cosign (one test) and crxpack on PATH (scripts/install-crxpack.sh installs it).
#
# Usage: test/run.sh
#
# The test_* functions and their helpers run through the loop at the end.
# shellcheck disable=SC2329
set -uo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
export REQUEST_LOG=$work/requests.jsonl SCENARIO_FILE=$work/scenario
echo ok >"$SCENARIO_FILE"
python3 "$root/test/stub_server.py" >"$work/port" &
stub=$!
trap 'kill "$stub" 2>/dev/null; rm -rf "$work"' EXIT
for _ in $(seq 50); do
  [ -s "$work/port" ] && break
  sleep 0.1
done
url=http://127.0.0.1:$(cat "$work/port")

export CWS_API=$url GOOGLE_TOKEN_URL=$url/token EDGE_API=$url POLL_SECONDS=0
export GOOGLE_CLIENT_ID=id GOOGLE_CLIENT_SECRET=secret GOOGLE_REFRESH_TOKEN=refresh
export CHROME_PUBLISHER_ID=pub CHROME_EXTENSION_ID=ext
export EDGE_CLIENT_ID=edge-id EDGE_API_KEY=edge-key EDGE_PRODUCT_ID=prod
# CI sets GITHUB_ACTIONS; the tests choose it themselves.
unset PUBLISH EDGE_NOTES TAG CHROME_SIGNING_PRIVATE_KEY GITHUB_ACTIONS

cws=$root/scripts/publish-cws.sh
edge=$root/scripts/publish-edge.sh
package=$root/scripts/package.sh
pkg=$work/pkg.zip
printf 'PK fake package' >"$pkg"
item=/publishers/pub/items/ext
product=/v1/products/prod

# Assertions. Each test runs in a subshell inside an `if`, where bash ignores
# set -e, so every assertion exits the subshell itself on failure.
# ok/fails <command...>: the command must succeed/fail; its output is kept in
# $work/last for says.
ok() { "$@" >"$work/last" 2>&1 || { cat "$work/last"; echo "expected success: $*"; exit 1; }; }
fails() { if "$@" >"$work/last" 2>&1; then cat "$work/last"; echo "expected failure: $*"; exit 1; fi; }
says() { grep -qF -- "$1" "$work/last" || { cat "$work/last"; echo "output lacks: $1"; exit 1; }; }
# seen <n> <method> <path>: the stub saw that request exactly n times.
seen() {
  local n
  n=$(jq -s --arg m "$2" --arg p "$3" '[.[] | select(.method == $m and .path == $p)] | length' "$REQUEST_LOG")
  [ "$n" = "$1" ] || { echo "$2 $3 seen $n times, want $1"; exit 1; }
}
# sent <path> <jq filter>: the first request to path satisfies the filter.
sent() {
  jq -se --arg p "$1" "[.[] | select(.path == \$p)][0] | $2" "$REQUEST_LOG" >/dev/null ||
    { echo "request to $1 fails $2"; exit 1; }
}
scenario() { echo "$1" >"$SCENARIO_FILE"; }

# --- Chrome Web Store --------------------------------------------------------

test_cws_uploads_and_submits() {
  export PUBLISH=true
  ok "$cws" "$pkg"
  seen 1 POST /token
  seen 1 POST "/upload/v2$item:upload"
  seen 1 POST "/v2$item:publish"
  sent "/upload/v2$item:upload" ".auth == \"Bearer tok\" and .bytes == $(wc -c <"$pkg")"
  says "Uploaded version 1.2.3 to ext"
  says "Submitted for review, state: PENDING_REVIEW"
}

test_cws_uploads_only_without_publish() {
  ok "$cws" "$pkg"
  seen 1 POST "/upload/v2$item:upload"
  seen 0 POST "/v2$item:publish"
  says "Not submitted"
}

test_cws_polls_an_async_upload() {
  export PUBLISH=true
  scenario upload_async
  ok "$cws" "$pkg"
  seen 1 GET "/v2$item:fetchStatus"
  seen 1 POST "/v2$item:publish"
}

test_cws_fails_on_a_failed_upload() {
  export PUBLISH=true
  scenario upload_fail
  fails "$cws" "$pkg"
  says "upload ended in state FAILED"
  seen 0 POST "/v2$item:publish"
}

test_cws_fails_on_a_rejected_token() {
  scenario token_fail
  fails "$cws" "$pkg"
  says "OAuth token refresh failed"
  says "invalid_grant"
  seen 0 POST "/upload/v2$item:upload"
}

test_cws_fails_without_an_access_token() {
  scenario token_missing
  fails "$cws" "$pkg"
  says "returned no access_token"
  seen 0 POST "/upload/v2$item:upload"
}

test_cws_masks_the_token_in_actions() {
  export GITHUB_ACTIONS=true
  ok "$cws" "$pkg"
  says "::add-mask::tok"
}

test_cws_url_encodes_the_credentials() {
  export GOOGLE_CLIENT_SECRET='s+e&c=r/t'
  ok "$cws" "$pkg"
  sent /token '.body | contains("client_secret=s%2Be%26c%3Dr%2Ft")'
}

test_cws_crx_upload_sends_the_crx_headers() {
  printf 'Cr24 fake crx' >"$work/ext.crx"
  ok "$cws" "$work/ext.crx"
  sent "/upload/v2$item:upload" '.upload_protocol == "raw" and .upload_file_name == "ext.crx"'
}

test_cws_zip_upload_sends_no_crx_headers() {
  ok "$cws" "$pkg"
  sent "/upload/v2$item:upload" '.upload_protocol == "" and .upload_file_name == ""'
}

test_cws_upload_is_an_octet_stream() {
  ok "$cws" "$pkg"
  sent "/upload/v2$item:upload" '.content_type == "application/octet-stream"'
}

test_cws_fails_on_a_rejected_publish() {
  export PUBLISH=true
  scenario publish_rejected
  fails "$cws" "$pkg"
  says "REJECTED"
}

test_cws_prints_publish_warnings() {
  export PUBLISH=true
  scenario publish_warnings
  ok "$cws" "$pkg"
  says "::warning::"
  says "listing is incomplete"
  says "Submitted for review, state: PENDING_REVIEW"
}

test_cws_prints_no_warning_for_an_empty_list() {
  export PUBLISH=true
  scenario publish_no_warnings
  ok "$cws" "$pkg"
  says "Submitted for review, state: PENDING_REVIEW"
  if grep -q '::warning::' "$work/last"; then
    cat "$work/last"
    echo "warned about an empty warnings list"
    exit 1
  fi
}

test_cws_network_failure_does_not_print_the_token_reply() {
  export CWS_API=http://127.0.0.1:1
  fails "$cws" "$pkg"
  says "Upload failed"
  if grep -q access_token "$work/last"; then
    cat "$work/last"
    echo "printed the OAuth reply"
    exit 1
  fi
}

test_cws_needs_every_variable() {
  unset CHROME_PUBLISHER_ID
  fails "$cws" "$pkg"
  says "CHROME_PUBLISHER_ID is not set"
  seen 0 POST /token
}

test_cws_needs_the_package() {
  fails "$cws" "$work/missing.zip"
  says "package not found"
}

# --- Edge Add-ons ------------------------------------------------------------

test_edge_uploads_and_submits() {
  export PUBLISH=true TAG=v1.2.3
  ok "$edge" "$pkg"
  seen 1 POST "$product/submissions/draft/package"
  seen 1 GET "$product/submissions/draft/package/operations/op1"
  seen 1 POST "$product/submissions"
  seen 1 GET "$product/submissions/operations/op2"
  sent "$product/submissions/draft/package" '.auth == "ApiKey edge-key"'
  sent "$product/submissions" '.body | contains("v1.2.3: the same package")'
  says "Submitted for certification."
}

test_edge_sends_custom_notes() {
  export PUBLISH=true EDGE_NOTES="Consent screen first."
  ok "$edge" "$pkg"
  sent "$product/submissions" '.body | contains("Consent screen first.")'
}

test_edge_uploads_only_without_publish() {
  ok "$edge" "$pkg"
  seen 1 POST "$product/submissions/draft/package"
  seen 0 POST "$product/submissions"
}

test_edge_fails_on_a_failed_operation() {
  export PUBLISH=true
  scenario edge_fail
  fails "$edge" "$pkg"
  says "Upload ended in state Failed"
  says "bad package"
  says "BadPackage"
  seen 0 POST "$product/submissions"
}

test_edge_upload_sends_the_client_id_and_a_zip() {
  ok "$edge" "$pkg"
  sent "$product/submissions/draft/package" '.client_id == "edge-id" and .content_type == "application/zip"'
}

test_edge_fails_on_an_http_error() {
  scenario edge_http_error
  fails "$edge" "$pkg"
  says "Upload failed"
  says "InvalidPackage"
  says "manifest is broken"
}

# --- package.sh ----------------------------------------------------------------

make_dist() {
  mkdir -p "$work/dist/assets" "$work/dist/.well-known"
  echo '{"manifest_version":3,"name":"t","version":"1.0.0"}' >"$work/dist/manifest.json"
  echo 'x' >"$work/dist/assets/app.js"
  echo 'y' >"$work/dist/.well-known/hidden"
}

test_package_zips_every_file() {
  make_dist
  ok "$package" "$work/dist" "$work/out/ext"
  diff <(printf '%s\n' .well-known/ .well-known/hidden assets/ assets/app.js manifest.json | sort) \
    <(unzip -Z1 "$work/out/ext.zip" | sort) || exit 1
  [ ! -e "$work/out/ext.crx" ] || { echo "signed without a key"; exit 1; }
  says "zip only"
}

test_package_replaces_a_stale_zip() {
  make_dist
  mkdir -p "$work/out"
  (cd "$work" && echo stale >stale.txt && zip -q out/ext.zip stale.txt)
  ok "$package" "$work/dist" "$work/out/ext"
  if unzip -Z1 "$work/out/ext.zip" | grep -qx stale.txt; then
    echo "an old file survived in the zip"
    exit 1
  fi
}

test_package_signs_with_a_key() {
  make_dist
  CHROME_SIGNING_PRIVATE_KEY=$(openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 2>/dev/null)
  export CHROME_SIGNING_PRIVATE_KEY
  ok "$package" "$work/dist" "$work/out/ext"
  [ "$(head -c 4 "$work/out/ext.crx")" = Cr24 ] || { echo "not a CRX"; exit 1; }
  says "extension id"
}

test_package_rejects_a_symlink() {
  make_dist
  ln -s /etc/hostname "$work/dist/leak"
  fails "$package" "$work/dist" "$work/out/ext"
  says "links or special files"
  [ ! -e "$work/out/ext.zip" ] || { echo "zipped anyway"; exit 1; }
}

test_package_needs_a_manifest() {
  mkdir -p "$work/empty"
  fails "$package" "$work/empty" "$work/out/ext"
  says "manifest.json not found"
}

# --- install-crxpack.sh ------------------------------------------------------

# The real script, with only its pinned hash changed: it must refuse a
# checksums.txt that is not the one pinned. Needs the network and cosign.
test_install_crxpack_rejects_an_unpinned_checksums_file() {
  command -v cosign >/dev/null || { echo "cosign is not on PATH"; exit 1; }
  sed 's/^CRXPACK_CHECKSUMS_SHA256=.*/CRXPACK_CHECKSUMS_SHA256=0000000000000000000000000000000000000000000000000000000000000000/' \
    "$root/scripts/install-crxpack.sh" >"$work/install.sh"
  chmod +x "$work/install.sh"
  fails "$work/install.sh" "$work/bin"
  says "does not match the pinned hash"
  [ ! -e "$work/bin/crxpack" ] || { echo "installed anyway"; exit 1; }
}

# --- runner ------------------------------------------------------------------

command -v crxpack >/dev/null || { echo "crxpack is not on PATH: run scripts/install-crxpack.sh" >&2; exit 1; }
failed=0
for t in $(declare -F | awk '$3 ~ /^test_/ { print $3 }'); do
  scenario ok
  : >"$REQUEST_LOG"
  rm -rf "$work/dist" "$work/out" "$work/empty"
  if (set +e; "$t") >"$work/test.log" 2>&1; then
    echo "ok   $t"
  else
    echo "FAIL $t"
    sed 's/^/     | /' "$work/test.log"
    failed=1
  fi
done
exit "$failed"
