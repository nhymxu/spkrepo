#!/usr/bin/env bash
# Build a DSM7 x86_64 .spk for Gitea (https://github.com/go-gitea/gitea)
# from source, following the same build recipe as the real, maintained
# SynoCommunity/spksrc gitea package (cross/gitea/Makefile,
# spk/gitea/Makefile): fetch Gitea's own release source archive, build
# with CGO/sqlite/bindata, embed config paths via ldflags, and package
# with the git dependency + dedicated-user + shared-folder wizard the
# real package uses.
#
# Run on an x86_64 Linux host with Go >= 1.27 (as declared by upstream's
# go.mod and pinned in build.requires), Node >= 24, `make`, gcc
# (CGO_ENABLED=1) -- no cross-compilation. Gitea's frontend build is
# pinned to a specific pnpm version via its own package.json
# "packageManager" field; run `corepack enable` once before this script
# so pnpm resolves and installs that pinned version automatically.
#
# Usage:
#   packages/gitea/build.sh --version 1.26.2 [--rev N] [--os-min-ver 7.0-40000] [--out DIR]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SHARED_DIR="${SCRIPT_DIR}/../_shared/spksrc-service"
# shellcheck source=../_shared/spk-package.sh
source "${SCRIPT_DIR}/../_shared/spk-package.sh"

spk_parse_build_args "$@"

spk_init_workdir

SRC_DIR="${WORK_DIR}/gitea-${VERSION}"
TARBALL_URL="https://github.com/go-gitea/gitea/archive/v${VERSION}.tar.gz"

spk_fetch_tarball "${TARBALL_URL}" "${SRC_DIR}"

# Persistent runtime paths, baked into the binary at build time (matches
# cross/gitea/Makefile). These are the *only* thing pointing Gitea at the
# pre-seeded conf.ini -- service-setup passes neither --config nor
# GITEA_WORK_DIR/GITEA_CUSTOM.
#
# The module path is read from go.mod instead of hardcoded: Gitea renamed its
# module from "code.gitea.io/gitea" to "gitea.dev" in 1.27, and the Go linker
# silently ignores a -X naming a symbol it can't resolve. A stale hardcoded
# path would not fail the build -- it would produce a binary that quietly
# falls back to <bindir>/custom/conf/app.ini and re-runs the web installer.
GO_MODULE="$(awk '$1 == "module" { print $2; exit }' "${SRC_DIR}/go.mod")"
if [ -z "${GO_MODULE}" ]; then
    echo "could not read module path from ${SRC_DIR}/go.mod" >&2
    exit 1
fi

PKG_VAR="/var/packages/gitea/var"

# symbol=value pairs. Note PIDFile is declared in package cmd (cmd/web.go),
# not modules/setting -- spksrc's Makefile targets setting.PIDFile, which
# resolves to nothing. Harmless there (service-setup passes --pid explicitly),
# but name the symbol that actually exists.
LDFLAG_SYMBOLS=(
    "${GO_MODULE}/modules/setting.CustomPath=${PKG_VAR}/custom"
    "${GO_MODULE}/modules/setting.CustomConf=${PKG_VAR}/conf.ini"
    "${GO_MODULE}/modules/setting.AppWorkPath=${PKG_VAR}"
    "${GO_MODULE}/cmd.PIDFile=${PKG_VAR}/gitea.pid"
)

# Deriving the module path covers a rename of the module itself, but a -X is
# dropped just as silently if the *variable* moves or is renamed, so confirm
# each target resolves before trusting it. This has to happen against the
# source: `make build` links with -s, leaving the finished binary with no
# symbol table, and grepping that binary for the injected paths proves nothing
# because the linker writes the -X payload in whether or not it resolved.
# `go doc` resolves a package-level identifier specifically -- a same-named
# struct field does not satisfy it.
#
# Preflight: `go doc` fails for reasons that have nothing to do with symbol
# names (a toolchain older than go.mod's `go` directive is the common one), and
# folding those into the loop below reports them as "upstream moved or renamed
# it" -- sending you after a rename that never happened. Establish that the
# module loads at all before attributing any failure to a moved symbol.
if ! (cd "${SRC_DIR}" && go doc "${GO_MODULE}/modules/setting" >/dev/null); then
    echo "cannot load ${GO_MODULE} with the active Go toolchain:" >&2
    (cd "${SRC_DIR}" && go doc "${GO_MODULE}/modules/setting") >&2 || true
    echo "This is a toolchain problem, not a missing symbol. go.mod requires" >&2
    echo "go $(awk '$1 == "go" { print $2; exit }' "${SRC_DIR}/go.mod");" >&2
    echo "setup-go pins GOTOOLCHAIN=local, so it will not self-upgrade." >&2
    exit 1
fi

for ldflag_symbol in "${LDFLAG_SYMBOLS[@]}"; do
    symbol="${ldflag_symbol%%=*}"
    if ! (cd "${SRC_DIR}" && go doc "${symbol%.*}" "${symbol##*.}" >/dev/null); then
        echo "ldflag target ${symbol} does not exist in ${SRC_DIR}, so the linker" >&2
        echo "would ignore it and the package would ignore its own conf.ini." >&2
        echo "Upstream moved or renamed it -- update LDFLAG_SYMBOLS." >&2
        exit 1
    fi
done

LDFLAGS="$(spk_ldflags_join "${LDFLAG_SYMBOLS[@]}")"

spk_make_go_build "${SRC_DIR}" "bindata sqlite sqlite_unlock_notify" "${LDFLAGS}"

# Gitea's own Makefile already defaults EXECUTABLE to "gitea" -- no
# rename needed (unlike forgejo, which forked from gitea but keeps that
# same binary name for a different reason).
BINARY="${SRC_DIR}/gitea"
spk_require_executable "${BINARY}"

DESCRIPTION="Community managed, self-hosted lightweight Git service, built from source at github.com/go-gitea/gitea."
# Web port for the Package Center "Open" button (http://<nas>:8418/)
# and the DSM Main Menu shortcut -- must match SERVICE_PORT in
# src/scripts/service-setup.
WEBUI_PORT=8418
spk_stage_webui "gitea" "Gitea" "${DESCRIPTION}" "${WEBUI_PORT}"

spk_stage_package "${BINARY}" "gitea"

spk_write_info "gitea" "Gitea" "${DESCRIPTION}" "git>=2" "${WEBUI_PORT}"

spk_append_icons

spk_write_archive "gitea"
