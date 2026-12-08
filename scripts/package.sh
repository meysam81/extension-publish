#!/usr/bin/env bash
# Packages a built extension as <out>.zip, plus <out>.crx signed with
# CHROME_SIGNING_PRIVATE_KEY (the PEM itself, not a path) when that is set.
# Signing runs crxpack, which must be on PATH (install-crxpack.sh puts it
# there). It never builds: the caller's build job does, without secrets, so no
# dependency code runs next to the key.
#
# Usage: package.sh <dist-dir> <out>   e.g. package.sh dist trawl -> trawl.zip
set -euo pipefail

usage="usage: package.sh <dist-dir> <out>"
dist=${1:?$usage}
out=$(realpath -m "${2:?$usage}")

if [ ! -f "$dist/manifest.json" ]; then
  echo "::error::$dist/manifest.json not found: is $dist the built extension?" >&2
  exit 1
fi
# Plain files and directories only: zip follows symlinks, and one to
# /proc/self/environ would ship the key.
special=$(find "$dist" ! -type f ! -type d)
if [ -n "$special" ]; then
  echo "::error::$dist holds links or special files:" >&2
  echo "$special" >&2
  exit 1
fi

mkdir -p "$(dirname "$out")"
# zip adds to an existing archive: start from an empty one.
rm -f "$out.zip" "$out.crx"
(cd "$dist" && zip -qr "$out.zip" .)
echo "Wrote $out.zip"

if [ -z "${CHROME_SIGNING_PRIVATE_KEY:-}" ]; then
  echo "No CHROME_SIGNING_PRIVATE_KEY: zip only."
  exit 0
fi
crxpack "$out.zip" "$out.crx"
