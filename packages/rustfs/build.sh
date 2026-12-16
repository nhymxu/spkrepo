#!/usr/bin/env bash
# Build a DSM7 x86_64 .spk for RustFS (https://github.com/rustfs/rustfs)
# from upstream's official prebuilt binary, following the packaging
# recipe of the SynoCommunity/spksrc `minio` and `garage` packages
# (spk/minio/Makefile, spk/garage/Makefile): a dedicated service
# account, a wizard-chosen data shared folder, root credentials
# collected by the wizard (MinIO) or generated at install (Garage),
# and a service-setup prestart that exports them to the server.
#
# Why prebuilt, and why musl, when spksrc's garage/minio build from
# source (cross/garage via cross-rust, cross/minio via cross-go)?
# docs/add-new-app-guide.md prefers prebuilt when upstream ships one,
# and RustFS ships official linux-x86_64 binaries on every GitHub
# release. The musl asset is a static-pie, stripped executable
# (`rustfs --version` reports x86_64-unknown-linux-musl), so it needs
# nothing from DSM's old glibc and no Rust toolchain in CI -- hence
# no build.requires file, and build-package.yml skips all toolchain
# setup. The trade-off is size: the binary is ~289 MB uncompressed
# (~112 MB in the .spk), console UI included, and cannot be shrunk
# without rebuilding from source.
#
# Upstream release naming (verified against the 1.0.7 release):
# the git tag has NO leading v ("1.0.7"), while the asset name does
# ("rustfs-linux-x86_64-musl-v1.0.7.zip", containing a single file,
# "rustfs"). So `--version 1.0.7` maps to
# https://github.com/rustfs/rustfs/releases/download/1.0.7/rustfs-linux-x86_64-musl-v1.0.7.zip
#
# Run anywhere with curl + unzip (or python3) -- the binary is not
# executed at build time, so this also works on macOS for a dry run.
#
# Usage:
#   packages/rustfs/build.sh --version 1.0.7 [--rev N] [--os-min-ver 7.0-40000] [--out DIR]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SHARED_DIR="${SCRIPT_DIR}/../_shared/spksrc-service"
# shellcheck source=../_shared/spk-package.sh
source "${SCRIPT_DIR}/../_shared/spk-package.sh"

spk_parse_build_args "$@"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR}"' EXIT
STAGE_DIR="${WORK_DIR}/stage"
PAYLOAD_DIR="${WORK_DIR}/payload"

ASSET="rustfs-linux-x86_64-musl-v${VERSION}.zip"
ZIP_URL="https://github.com/rustfs/rustfs/releases/download/${VERSION}/${ASSET}"
ZIP_FILE="${WORK_DIR}/${ASSET}"

echo "fetching ${ZIP_URL} ..." >&2
curl -fsSL "${ZIP_URL}" -o "${ZIP_FILE}"

# Verify against upstream's SHA256SUMS when the release publishes one
# (it does as of 1.0.7). A checksum mismatch is fatal; a missing
# SHA256SUMS (older releases) only warns, matching the repo's other
# build.sh scripts, which do not verify either.
SUMS_URL="https://github.com/rustfs/rustfs/releases/download/${VERSION}/SHA256SUMS"
if curl -fsSL "${SUMS_URL}" -o "${WORK_DIR}/SHA256SUMS" 2>/dev/null; then
    expected="$(awk -v asset="${ASSET}" '$2 == asset { print $1; exit }' "${WORK_DIR}/SHA256SUMS")"
    if [ -n "${expected}" ]; then
        if command -v sha256sum >/dev/null 2>&1; then
            actual="$(sha256sum "${ZIP_FILE}" | awk '{ print $1 }')"
        else
            actual="$(shasum -a 256 "${ZIP_FILE}" | awk '{ print $1 }')"
        fi
        if [ "${actual}" != "${expected}" ]; then
            echo "sha256 mismatch for ${ASSET}: expected ${expected}, got ${actual}" >&2
            exit 1
        fi
        echo "sha256 verified (${ASSET})" >&2
    else
        echo "warning: ${ASSET} not listed in SHA256SUMS, skipping verification" >&2
    fi
else
    echo "warning: no SHA256SUMS for release ${VERSION}, skipping verification" >&2
fi

# The zip contains exactly one file at its root: the "rustfs" binary.
if command -v unzip >/dev/null 2>&1; then
    unzip -q -o "${ZIP_FILE}" -d "${WORK_DIR}/unpacked"
else
    python3 -m zipfile -e "${ZIP_FILE}" "${WORK_DIR}/unpacked"
fi

BINARY="${WORK_DIR}/unpacked/rustfs"
if [ ! -f "${BINARY}" ]; then
    echo "expected a single 'rustfs' binary at the zip root, found:" >&2
    ls -la "${WORK_DIR}/unpacked" >&2
    exit 1
fi
chmod +x "${BINARY}"

spk_stage_package "${BINARY}" "rustfs"

cat >"${STAGE_DIR}/INFO" <<EOF
package="rustfs"
version="${PKG_VERSION}"
arch="x86_64"
os_min_ver="${OS_MIN_VER}"
displayname="RustFS"
description="High-performance S3-compatible object storage (MinIO successor), from upstream's official musl binary at github.com/rustfs/rustfs."
maintainer="Dung Nguyen (nhymxu)"
maintainer_url="https://github.com/nhymxu/spkrepo"
startable="yes"
EOF

spk_append_icons

spk_write_archive "rustfs"
