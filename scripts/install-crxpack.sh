#!/usr/bin/env bash
# Installs the pinned crxpack release into <dir>, checked before it runs:
# cosign verifies that checksums.txt was signed by crxpack's release workflow,
# run from meysam81/crxpack on main; sha256sum checks the archive against it;
# the binary must report the pinned version. checksums.txt must also hash to
# CRXPACK_CHECKSUMS_SHA256, so a pinned extension-publish commit fixes the
# exact crxpack binary even if the release is later changed. Renovate bumps
# only the version: a crxpack bump fails CI until the hash is updated to the
# sha256 of the new release's cosign-verified checksums.txt.
#
# Usage: install-crxpack.sh <dir>
# Needs: curl, cosign, sha256sum, tar.
set -euo pipefail

# renovate: github-releases=meysam81/crxpack
CRXPACK_VERSION=v0.0.1
CRXPACK_CHECKSUMS_SHA256=6fa6c611879e81ddaea2336016e7b3236d0e5fd9348e93304d01b6e3bc2e4e90
identity=https://github.com/meysam81/crxpack/.github/workflows/release.yml@refs/heads/main

dir=${1:?usage: install-crxpack.sh <dir>}
case $(uname -m) in
  x86_64) arch=amd64 ;;
  aarch64 | arm64) arch=arm64 ;;
  *)
    echo "::error::no crxpack build for $(uname -m)" >&2
    exit 1
    ;;
esac
os=$(uname -s | tr '[:upper:]' '[:lower:]')
version=${CRXPACK_VERSION#v}
archive=crxpack_${version}_${os}_${arch}.tar.gz
base=https://github.com/meysam81/crxpack/releases/download/$CRXPACK_VERSION
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

for f in "$archive" checksums.txt checksums.txt.sigstore.json; do
  curl -sSfL --retry 3 -o "$tmp/$f" "$base/$f"
done
cosign verify-blob --bundle "$tmp/checksums.txt.sigstore.json" \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  --certificate-identity "$identity" \
  --certificate-github-workflow-repository meysam81/crxpack \
  "$tmp/checksums.txt"
if ! echo "$CRXPACK_CHECKSUMS_SHA256  $tmp/checksums.txt" | sha256sum -c --quiet -; then
  echo "::error::checksums.txt of crxpack $CRXPACK_VERSION does not match the pinned hash" >&2
  exit 1
fi
(cd "$tmp" && sha256sum --ignore-missing -c checksums.txt)

mkdir -p "$dir"
tar -xzf "$tmp/$archive" -C "$dir" crxpack
got=$("$dir/crxpack" -version)
if [ "$got" != "$version" ]; then
  echo "::error::crxpack reports version $got, want $version" >&2
  exit 1
fi
echo "Installed crxpack $got in $dir"
