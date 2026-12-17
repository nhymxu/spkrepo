#!/usr/bin/env bash
# Build a DSM7 x86_64 .spk for Forgejo (https://codeberg.org/forgejo/forgejo)
# from source, following the same build recipe as the real, maintained
# SynoCommunity/spksrc forgejo package (cross/forgejo/Makefile,
# spk/forgejo/Makefile): fetch Forgejo's own vendored-deps source
# tarball, build with CGO/sqlite/bindata, embed config paths via ldflags,
# and package with the git dependency + dedicated-user + shared-folder
# wizard the real package uses.
#
# Run on an x86_64 Linux host with Go >= 1.26, Node >= 20, `make`, gcc
# (CGO_ENABLED=1) -- no cross-compilation.
#
# Usage:
#   packages/forgejo/build.sh --version 15.0.4 [--rev N] [--os-min-ver 7.0-40000] [--out DIR]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SHARED_DIR="${SCRIPT_DIR}/../_shared/spksrc-service"
# shellcheck source=../_shared/spk-package.sh
source "${SCRIPT_DIR}/../_shared/spk-package.sh"

spk_parse_build_args "$@"

spk_init_workdir

SRC_DIR="${WORK_DIR}/forgejo-src-${VERSION}"
TARBALL_URL="https://codeberg.org/forgejo/forgejo/releases/download/v${VERSION}/forgejo-src-${VERSION}.tar.gz"

spk_fetch_tarball "${TARBALL_URL}" "${SRC_DIR}"

# Persistent runtime paths, baked into the binary at build time (matches
# cross/forgejo/Makefile) so Forgejo has sane defaults even without the
# env vars start-stop-status also sets.
PKG_VAR="/var/packages/forgejo/var"
LDFLAGS="-X \"forgejo.org/modules/setting.CustomPath=${PKG_VAR}/custom\""
LDFLAGS="${LDFLAGS} -X \"forgejo.org/modules/setting.CustomConf=${PKG_VAR}/conf.ini\""
LDFLAGS="${LDFLAGS} -X \"forgejo.org/modules/setting.AppWorkPath=${PKG_VAR}\""
LDFLAGS="${LDFLAGS} -X \"forgejo.org/modules/setting.PIDFile=${PKG_VAR}/forgejo.pid\""

spk_make_go_build "${SRC_DIR}" "bindata timetzdata sqlite sqlite_unlock_notify" "${LDFLAGS}"

# Binary is intentionally not renamed -- forgejo forked from gitea and
# keeps the binary name "gitea" (matches upstream's own build).
BINARY="${SRC_DIR}/gitea"
spk_require_executable "${BINARY}"

DESCRIPTION="Self-hosted lightweight Git forge, built from source at codeberg.org/forgejo/forgejo."
# Web port for the Package Center "Open" button (http://<nas>:8620/)
# and the DSM Main Menu shortcut -- must match SERVICE_PORT in
# src/scripts/service-setup.
WEBUI_PORT=8620
spk_stage_webui "forgejo" "Forgejo" "${DESCRIPTION}" "${WEBUI_PORT}"

spk_stage_package "${BINARY}" "gitea"

spk_write_info "forgejo" "Forgejo" "${DESCRIPTION}" "git>=2" "${WEBUI_PORT}"

spk_append_icons

spk_write_archive "forgejo"
