#!/usr/bin/env bash
# Shared staging/packaging helpers for packages/<app>/build.sh scripts.
# Sourced (not executed) -- each function reads/writes globals the caller
# is expected to have set (SCRIPT_DIR, SHARED_DIR, WORK_DIR, STAGE_DIR,
# PAYLOAD_DIR, VERSION, OUT_DIR), matching how the rest of each build.sh
# already threads those paths through. Everything here is the part of the
# recipe that's identical across every package -- app-specific bits (source
# fetch, build flags, INFO fields) stay in each package's own build.sh.

# Parses --version/--rev/--os-min-ver/--out into VERSION/REV/PKG_VERSION/
# OS_MIN_VER/OUT_DIR. VERSION stays the bare upstream version (used to
# fetch upstream source); PKG_VERSION ("<version>-<rev>") is the DSM
# package version -- INFO's version= and the .spk filename -- so a
# packaging-only rebuild (no upstream change) bumps --rev instead of
# faking a new upstream version. Requires SCRIPT_DIR set by the caller.
# Exits 1 on unknown arg or missing --version.
spk_parse_build_args() {
    OS_MIN_VER="7.0-40000"
    OUT_DIR="${SCRIPT_DIR}/dist"
    VERSION=""
    REV="1"

    while [ $# -gt 0 ]; do
        case "$1" in
            --version)
                VERSION="$2"
                shift 2
                ;;
            --rev)
                REV="$2"
                shift 2
                ;;
            --os-min-ver)
                OS_MIN_VER="$2"
                shift 2
                ;;
            --out)
                OUT_DIR="$2"
                shift 2
                ;;
            *)
                echo "unknown argument: $1" >&2
                exit 1
                ;;
        esac
    done

    if [ -z "${VERSION}" ]; then
        echo "usage: $(basename "$0") --version X.Y.Z [--rev N] [--os-min-ver 7.0-40000] [--out DIR]" >&2
        exit 1
    fi

    PKG_VERSION="${VERSION}-${REV}"
}

# Populates STAGE_DIR with package.tgz (binary + conf.ini, plus the
# app/ DSM-UI tree when spk_stage_webui staged one -- hence that helper
# must run BEFORE this one), the generic DSM7 lifecycle scripts vendored
# in SHARED_DIR plus this package's own service-setup, and the
# conf/wizard trees. Requires SCRIPT_DIR, SHARED_DIR, STAGE_DIR,
# PAYLOAD_DIR set by the caller.
# Args: BINARY_PATH BINARY_DEST_NAME
spk_stage_package() {
    local binary_path="$1"
    local binary_dest_name="$2"

    mkdir -p "${STAGE_DIR}" "${PAYLOAD_DIR}/bin" "${PAYLOAD_DIR}/var"
    cp "${binary_path}" "${PAYLOAD_DIR}/bin/${binary_dest_name}"
    chmod +x "${PAYLOAD_DIR}/bin/${binary_dest_name}"
    cp "${SCRIPT_DIR}/src/conf.ini" "${PAYLOAD_DIR}/var/conf.ini"
    if [ -d "${PAYLOAD_DIR}/app" ]; then
        tar czf "${STAGE_DIR}/package.tgz" -C "${PAYLOAD_DIR}" bin var app
    else
        tar czf "${STAGE_DIR}/package.tgz" -C "${PAYLOAD_DIR}" bin var
    fi

    mkdir -p "${STAGE_DIR}/scripts"
    cp "${SHARED_DIR}/"* "${STAGE_DIR}/scripts/"
    rm -f "${STAGE_DIR}/scripts/NOTICE.md"
    cp "${SCRIPT_DIR}/src/scripts/service-setup" "${STAGE_DIR}/scripts/service-setup"
    chmod +x "${STAGE_DIR}/scripts/"preinst "${STAGE_DIR}/scripts/"postinst \
        "${STAGE_DIR}/scripts/"preuninst "${STAGE_DIR}/scripts/"postuninst \
        "${STAGE_DIR}/scripts/"preupgrade "${STAGE_DIR}/scripts/"postupgrade \
        "${STAGE_DIR}/scripts/"start-stop-status "${STAGE_DIR}/scripts/"installer.dsm7

    cp -R "${SCRIPT_DIR}/src/conf" "${STAGE_DIR}/conf"
    cp -R "${SCRIPT_DIR}/src/wizard" "${STAGE_DIR}/WIZARD_UIFILES"
}

# Generates app/images/<pkg>-<size>.png at every size DSM substitutes
# for the {0} in app/config's icon pattern, from SCRIPT_DIR/icon_256.png
# (the same sizes SynoCommunity ships). Needs ImageMagick's convert or
# magick (preinstalled on GitHub's ubuntu runners), or macOS sips;
# falls back to shipping only the committed 72/256 icons -- DSM then
# has fewer sizes to pick from, but the .spk still builds anywhere.
# Args: IMAGES_DIR PACKAGE_NAME
spk_stage_app_icons() {
    local images_dir="$1" package_name="$2"
    local src="${SCRIPT_DIR}/icon_256.png"
    local tool="" size dest
    if command -v magick >/dev/null 2>&1; then
        tool="magick"
    elif command -v convert >/dev/null 2>&1; then
        tool="convert"
    elif command -v sips >/dev/null 2>&1; then
        tool="sips"
    fi
    if [ -z "${tool}" ]; then
        cp "${SCRIPT_DIR}/icon_72.png" "${images_dir}/${package_name}-72.png"
        cp "${src}" "${images_dir}/${package_name}-256.png"
        return 0
    fi
    for size in 16 24 32 48 64 72 256; do
        dest="${images_dir}/${package_name}-${size}.png"
        case "${tool}" in
            convert|magick)
                "${tool}" "${src}" -resize "${size}x${size}" "${dest}"
                ;;
            sips)
                sips -z "${size}" "${size}" "${src}" --out "${dest}" >/dev/null
                ;;
        esac
    done
}

# Stages the DSM web-UI registration into PAYLOAD_DIR/app -- the
# app/config ".url" entry (keyed by the dsmappname spk_write_info
# emits), the app/<pkg>.sc firewall protocol file conf/resource's
# port-config points at, and the resized menu icons -- for
# spk_stage_package to fold into package.tgz. Call BEFORE
# spk_stage_package. This is what makes DSM show the package in Main
# Menu and provides the target for Package Center's "Open" button;
# the button's link itself is the admin* INFO fields (same port).
# The shapes are SynoCommunity/spksrc's generated ones
# (mk/spksrc.service.mk), byte-for-byte. Requires PAYLOAD_DIR and
# SCRIPT_DIR set by the caller.
# Args: PACKAGE DISPLAYNAME DESCRIPTION PORT
spk_stage_webui() {
    local package_name="$1" displayname="$2" description="$3" port="$4"
    local app_dir="${PAYLOAD_DIR}/app"
    local desc_escaped
    desc_escaped="$(printf '%s' "${description}" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')"

    mkdir -p "${app_dir}/images"
    cat >"${app_dir}/config" <<EOF
{
    ".url": {
        "com.synocommunity.packages.${package_name}": {
            "title": "${displayname}",
            "desc": "${desc_escaped}",
            "icon": "images/${package_name}-{0}.png",
            "type": "url",
            "protocol": "http",
            "port": "${port}",
            "url": "/",
            "allUsers": true,
            "grantPrivilege": "all",
            "advanceGrantPrivilege": true
        }
    }
}
EOF
    cat >"${app_dir}/${package_name}.sc" <<EOF
[${package_name}]
title="${displayname} (HTTP)"
desc="${displayname}"
port_forward="yes"
dst.ports="${port}/tcp"
EOF
    spk_stage_app_icons "${app_dir}/images" "${package_name}"
}

# Appends the DSM Package Center icon fields to STAGE_DIR/INFO. DSM reads the
# *installed* package's thumbnail (SYNO.Core.Package.Thumb) from these base64
# PNGs in INFO -- not from the catalog's thumbnail URL, which only covers the
# Community browse view. package_icon must be 72x72, package_icon_256 256x256.
# base64 must be single-line (DSM parses INFO one key="value" per line).
# Reads icon_72.png / icon_256.png from SCRIPT_DIR; requires both to exist.
spk_append_icons() {
    local icon_72="${SCRIPT_DIR}/icon_72.png"
    local icon_256="${SCRIPT_DIR}/icon_256.png"
    local f
    for f in "${icon_72}" "${icon_256}"; do
        if [ ! -f "${f}" ]; then
            echo "missing required icon: ${f}" >&2
            exit 1
        fi
    done
    # Read via stdin and strip newlines so it's single-line on both GNU
    # (wraps at 76 cols) and BSD/macOS base64 -- neither takes a positional
    # filename portably, and GNU's -w0 flag is unknown to BSD.
    {
        printf 'package_icon="%s"\n' "$(base64 <"${icon_72}" | tr -d '\n')"
        printf 'package_icon_256="%s"\n' "$(base64 <"${icon_256}" | tr -d '\n')"
    } >>"${STAGE_DIR}/INFO"
}

# Tars STAGE_DIR (which must already contain INFO, written by the caller)
# into the final .spk under OUT_DIR. Requires OUT_DIR, STAGE_DIR,
# PKG_VERSION set by the caller.
# Args: PACKAGE_NAME
spk_write_archive() {
    local package_name="$1"

    mkdir -p "${OUT_DIR}"
    SPK_PATH="${OUT_DIR}/${package_name}-${PKG_VERSION}-x86_64.spk"
    tar cf "${SPK_PATH}" -C "${STAGE_DIR}" INFO package.tgz scripts conf WIZARD_UIFILES
    echo "wrote ${SPK_PATH}"
}

# Creates WORK_DIR (removed on EXIT) and the derived STAGE_DIR/PAYLOAD_DIR
# every build.sh stages into. Sets globals in the caller's shell.
spk_init_workdir() {
    WORK_DIR="$(mktemp -d)"
    trap 'rm -rf "${WORK_DIR}"' EXIT
    STAGE_DIR="${WORK_DIR}/stage"
    PAYLOAD_DIR="${WORK_DIR}/payload"
}

# Fetches URL to a tarball under WORK_DIR and extracts it into DEST_DIR,
# stripping the first path component (upstream release tarballs wrap the
# tree in a single top-level directory). Requires WORK_DIR set.
# Args: URL DEST_DIR
spk_fetch_tarball() {
    local url="$1" dest_dir="$2"
    local tarball
    tarball="${WORK_DIR}/$(basename "${url}")"
    echo "fetching ${url} ..." >&2
    curl -fsSL "${url}" -o "${tarball}"
    mkdir -p "${dest_dir}"
    tar xzf "${tarball}" -C "${dest_dir}" --strip-components=1
}

# Unpacks a zip archive into DEST_DIR, via unzip when available and
# python3's stdlib zipfile otherwise (macOS dry runs may lack unzip).
# Args: ZIP_FILE DEST_DIR
spk_unpack_zip() {
    local zip_file="$1" dest_dir="$2"
    if command -v unzip >/dev/null 2>&1; then
        unzip -q -o "${zip_file}" -d "${dest_dir}"
    else
        python3 -m zipfile -e "${zip_file}" "${dest_dir}"
    fi
}

# Verifies FILE against the ASSET entry in a SHA256SUMS file fetched from
# SUMS_URL. A checksum mismatch is fatal; a missing SHA256SUMS -- or one
# that does not list ASSET -- only warns, so older upstream releases
# without published sums still build. Requires WORK_DIR and VERSION set.
# Args: FILE SUMS_URL ASSET
spk_verify_sha256sums() {
    local file="$1" sums_url="$2" asset="$3"
    local sums_file="${WORK_DIR}/SHA256SUMS" expected actual
    if curl -fsSL "${sums_url}" -o "${sums_file}" 2>/dev/null; then
        expected="$(awk -v asset="${asset}" '$2 == asset { print $1; exit }' "${sums_file}")"
        if [ -n "${expected}" ]; then
            if command -v sha256sum >/dev/null 2>&1; then
                actual="$(sha256sum "${file}" | awk '{ print $1 }')"
            else
                actual="$(shasum -a 256 "${file}" | awk '{ print $1 }')"
            fi
            if [ "${actual}" != "${expected}" ]; then
                echo "sha256 mismatch for ${asset}: expected ${expected}, got ${actual}" >&2
                exit 1
            fi
            echo "sha256 verified (${asset})" >&2
        else
            echo "warning: ${asset} not listed in SHA256SUMS, skipping verification" >&2
        fi
    else
        echo "warning: no SHA256SUMS for release ${VERSION}, skipping verification" >&2
    fi
}

# Fails the build unless PATH is an executable file.
# Args: PATH
spk_require_executable() {
    local binary_path="$1"
    if [ ! -x "${binary_path}" ]; then
        echo "build did not produce an executable at ${binary_path}" >&2
        exit 1
    fi
}

# Runs upstream's `make build` for a Go+CGO app with the repo-standard
# flags. Requires SRC_DIR contents and VERSION set by the caller.
# Args: SRC_DIR TAGS LDFLAGS
spk_make_go_build() {
    local src_dir="$1" tags="$2" ldflags="$3"
    echo "building (make build, TAGS=${tags}) ..." >&2
    (
        cd "${src_dir}"
        CGO_ENABLED=1 \
        EXTRA_GOFLAGS=-buildvcs=false \
        LDFLAGS="${ldflags}" \
        TAGS="${tags}" \
        GITEA_VERSION="${VERSION}" \
            make build
    )
}

# Joins symbol=value pairs into a linker -X flags string for LDFLAGS:
# -X "sym1=val1" -X "sym2=val2". Prints to stdout (capture with $(...)).
# Args: SYMBOL=VALUE...
spk_ldflags_join() {
    local joined="" symbol
    for symbol in "$@"; do
        joined="${joined}${joined:+ }-X \"${symbol}\""
    done
    printf '%s' "${joined}"
}

# Writes STAGE_DIR/INFO. Field order and the maintainer defaults are
# identical across every package; only these values differ per app.
# INSTALL_DEP_PACKAGES is optional -- omit the argument (or pass "")
# to leave the line out entirely. ADMIN_PORT is likewise optional;
# when given (ADMIN_URL defaults to "/"), it emits the admin*
# fields DSM combines into the Package Center "Open" button link
# (adminprotocol://<nas>:<port><url> -- <nas> is whichever host DSM
# itself is being served from, never a baked-in address) plus the
# dsmuidir/dsmappname registration for spk_stage_webui's app/config.
# The dsmappname keeps SynoCommunity's com.synocommunity.packages.*
# namespace: these packages share INFO's package= name with
# SynoCommunity's, so an upgrade keeps the same DSM app identity
# (and desktop shortcut) instead of orphaning the old one.
# checkport="no" comes with it: adminport is the service's own
# listening port, so DSM's default port-conflict check fires
# against the package itself whenever it is reinstalled (manual
# .spk upload) while still running -- "Port <p> configured for
# this package is either used by another service...". The cost
# is no warning if some *other* service holds the port on a
# fresh install (the service then just fails to bind); with
# fixed, deliberately nonstandard per-package ports that's the
# right trade.
# Requires STAGE_DIR, PKG_VERSION and OS_MIN_VER set by the caller.
# Args: PACKAGE DISPLAYNAME DESCRIPTION [INSTALL_DEP_PACKAGES] [ADMIN_PORT] [ADMIN_URL]
spk_write_info() {
    local package_name="$1" displayname="$2" description="$3"
    local install_dep_packages="${4:-}"
    local admin_port="${5:-}"
    local admin_url="${6:-/}"
    cat >"${STAGE_DIR}/INFO" <<EOF
package="${package_name}"
version="${PKG_VERSION}"
arch="x86_64"
os_min_ver="${OS_MIN_VER}"
displayname="${displayname}"
description="${description}"
maintainer="Dung Nguyen (nhymxu)"
maintainer_url="https://github.com/nhymxu/spkrepo"
EOF
    if [ -n "${install_dep_packages}" ]; then
        printf 'install_dep_packages="%s"\n' "${install_dep_packages}" >>"${STAGE_DIR}/INFO"
    fi
    printf 'startable="yes"\n' >>"${STAGE_DIR}/INFO"
    if [ -n "${admin_port}" ]; then
        {
            printf 'adminprotocol="http"\n'
            printf 'adminport="%s"\n' "${admin_port}"
            printf 'adminurl="%s"\n' "${admin_url}"
            printf 'dsmuidir="app"\n'
            printf 'dsmappname="com.synocommunity.packages.%s"\n' "${package_name}"
            printf 'checkport="no"\n'
        } >>"${STAGE_DIR}/INFO"
    fi
}
