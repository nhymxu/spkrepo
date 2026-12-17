# Adding a new app package

How to turn "an app that runs as a binary" into a DSM7 x86_64 `.spk` that
gets built, released, and published into `data/packages.json`, following
the pattern established by `packages/forgejo/` and `packages/gitea/`
(two worked examples -- read either `README.md` and `build.sh` alongside
this guide; they're nearly identical since Forgejo is a Gitea fork).

This guide only covers the *build-one-app* side. The catalog-*serving*
side (root static site, `future-deployments/`) doesn't change per app.

## 1. Decide binary sourcing strategy

- **Prebuilt (preferred when available):** the app publishes official
  `linux-amd64` binaries on its own releases -- `build.sh` just
  downloads and repackages. Simplest, no toolchain needed in CI.
- **Build from source:** clone at a tag and compile natively on the
  `ubuntu-latest` (x86_64) runner -- no cross-compilation. Only do this
  if the app has no prebuilt binary, or you need custom build flags.
  See `packages/forgejo/build.sh` for a working Go+Node example.

## 2. Pick minimal vs. production-grade scripts

Two tracks, pick based on whether the app needs persistent user data in
a NAS shared folder:

- **Minimal** (an app with no meaningful persistent state, or that's
  fine storing everything under its own package var dir): a single
  hand-written `scripts/start-stop-status` using `$SYNOPKG_PKGDEST`/
  `$SYNOPKG_PKGVAR` directly, `conf/privilege` omitted (runs as root).
  Faster to write, fewer moving parts.
- **Production-grade** (an app that should store data in a
  user-chosen shared folder, run as a non-root dedicated account, etc.):
  follow `packages/forgejo/src/` as the reference --
  vendor spksrc's generic lifecycle scripts (see step 4) rather than
  hand-rolling the DSM7 privilege/resource mechanics, since those
  aren't fully documented publicly and are easy to get subtly wrong.

## 2b. Decide: Package Center "Open" button (and Main Menu shortcut)

DSM's **Open** button is not a separate feature from the Main Menu
shortcut -- both come from one registration: `adminprotocol`/
`adminport`/`adminurl` in `INFO` (DSM builds the link as
`http://<host DSM is served from>:<port><path>`), plus
`dsmuidir`/`dsmappname` and an `app/config` `.url` entry in
`package.tgz`. In this repo `spk_stage_webui` + the `ADMIN_PORT`
args to `spk_write_info` emit all of it (plus `checkport="no"` and
the `app/<pkg>.sc` firewall profile) -- or none of it, if you omit
both. SynoCommunity has a middle option (adminport only, Open
button without a menu shortcut, e.g. `minio`); we don't currently.

**Give the package an Open button only if all of these hold:**

- It runs as a startable service (`startable="yes"`) -- "Open" only
  makes sense against a running package.
- It serves a human-facing web UI a user opens in a browser to use
  or administer the app (Forgejo/Gitea login, RustFS console) --
  not just a machine API other programs talk to.
- That UI's address is knowable at build time: a fixed port (and
  path, if not `/`) we choose in `service-setup`/`conf.ini`. DSM
  substitutes the NAS host, but never the port -- a button pointing
  at a port the user later changes in `conf.ini` silently lies.

**No button when:** CLI/toolbox/meta packages (nothing to open);
protocol/API-only daemons with no UI (if such an app also has a
console, the button points at the *console* port -- RustFS 8631,
not its 8630 S3 API port; MinIO's 9001, not 9000); the UI is only
reachable behind a per-install reverse-proxy path we can't know at
build time; or the "UI" is a one-off first-run installer that
disappears once setup is done.

Costs of saying yes: `checkport="no"` (no DSM warning if another
service grabs the port on a fresh install), a fixed-port commitment
(changing the port later means changing `service-setup`, `WEBUI_PORT`
in `build.sh`, and the generated `.sc` together -- bump `--rev`), menu
icons at 7 sizes, and `allUsers: true` visibility (the app's own login
still gates access; the shortcut itself is not the security boundary).

## 3. Scaffold `packages/<app>/`

Minimal track:

```
packages/<app>/
  build.sh
  build.requires        # optional, only if build.sh needs go and/or node
                        # (go, or go>=X.Y to pin a minimum; node)
  src/
    scripts/
      start-stop-status
  README.md
```

Production-grade track (see `packages/forgejo/` or `packages/gitea/` for
a complete example) reuses the **already-vendored** generic scripts at
`packages/_shared/spksrc-service/` -- don't re-vendor them per package:

```
packages/_shared/spksrc-service/    # shared by every package, create once
  functions            # vendored verbatim from spksrc
  installer.dsm7        # vendored verbatim from spksrc
  start-stop-status     # vendored verbatim from spksrc
  preinst/postinst/preuninst/postuninst/preupgrade/postupgrade  # generic wrappers, app-agnostic
  NOTICE.md               # BSD-3 attribution

packages/<app>/
  build.sh
  build.requires        # optional, only if build.sh needs go and/or node
                        # (go, or go>=X.Y to pin a minimum; node)
  src/
    scripts/
      service-setup          # the only script that's actually app-specific
    conf/
      privilege
      resource
    wizard/
      install_uifile
      upgrade_uifile
    conf.ini (or equivalent config template, if needed)
  README.md
```

`build.sh` copies everything from `packages/_shared/spksrc-service/`
plus this app's own `service-setup` into the same staged `scripts/`
directory at build time (see step 4) -- they must end up as siblings
there, not in the source tree.

## 4. Write `build.sh`

Args: `--version X.Y.Z` (required), `--rev N` (default `1` -- the DSM
package revision; bump it for a packaging-only rebuild of the same
upstream `--version`, e.g. a `service-setup`/`conf` fix with no new
upstream release), `--os-min-ver` (default `7.0-40000`, i.e. DSM7),
`--out DIR`. Steps:

1. Fetch or build the binary for linux/amd64.
2. `tar czf package.tgz` containing the binary (+ any required static
   assets, + a pre-seeded config template under `var/` if using the
   production-grade track) -- this becomes `$SYNOPKG_PKGDEST` on the NAS.
3. Minimal track: copy `src/scripts/` in, `chmod +x scripts/*`.
   Production-grade track: copy every file from
   `packages/_shared/spksrc-service/` plus this app's own
   `src/scripts/service-setup` into the staged `scripts/` dir
   (`chmod +x` all the lifecycle scripts), and also copy
   `src/conf/` and `src/wizard/` in as top-level
   `.spk` entries.
4. Generate `INFO` via heredoc (no template engine) with at least:
   `package`, `version` (use `PKG_VERSION`, i.e. `<version>-<rev>`, not
   the bare `VERSION` -- see `packages/_shared/spk-package.sh`'s
   `spk_parse_build_args`), `arch="x86_64"`, `os_min_ver`, `displayname`,
   `description`, `maintainer`, `maintainer_url`, `startable="yes"`, and
   `install_dep_packages="..."` for any other DSM package this one
   needs at runtime (e.g. Forgejo needs `git>=2`, since Git-based apps
   need the `git` binary on `PATH`  -- check this for your app too).
   If §2b says the package gets an Open button, use `spk_write_info`'s
   `ADMIN_PORT`/`ADMIN_URL` args (and stage `app/` via
   `spk_stage_webui` before `spk_stage_package`) instead of hand-writing
   the `admin*`/`dsm*` fields.
5. `tar cf $OUT/<app>-<version>-<rev>-x86_64.spk -C staging INFO package.tgz scripts [conf wizard]`
   -- the outer `.spk` container is a **plain, uncompressed** tar.

## 5. Minimal track: `src/scripts/start-stop-status`

- Use the DSM-provided `$SYNOPKG_PKGDEST` (install dir) and
  `$SYNOPKG_PKGVAR` (persistent data dir, survives upgrades) env vars --
  never hardcode `/var/packages/...` paths.
- pidfile-based start/stop/status.
- Point the app's config/data paths at `$SYNOPKG_PKGVAR` so state
  survives package upgrades.

## 5b. Production-grade track: vendor spksrc's generic lifecycle scripts

DSM7's dedicated-service-account + shared-folder-grant mechanism
(`conf/privilege`/`conf/resource`) isn't documented well enough to
safely hand-roll from scratch. Instead:

- If `packages/_shared/spksrc-service/` doesn't exist yet, vendor
  `mk/spksrc.service/{functions,installer.dsm7,start-stop-status}` from
  `SynoCommunity/spksrc` **verbatim** (3-clause BSD, attribution
  required -- add a `NOTICE.md`), plus write generic `preinst`/
  `postinst`/`preuninst`/`postuninst`/`preupgrade`/`postupgrade` wrapper
  scripts that source `installer.dsm7` and call the matching function.
  If it already exists (it does, as of `packages/forgejo/` and
  `packages/gitea/`), just reuse it -- don't vendor a second copy.
- Write an app-specific `scripts/service-setup` (`SERVICE_COMMAND`,
  `SVC_BACKGROUND=y`, port, any extra `PATH` entries the app needs,
  `service_postinst()` for config templating).
- `conf/privilege`: `{"defaults": {"run-as": "package"}}` (per
  [Synology's developer guide](https://help.synology.com/developer-guide/privilege/privilege_config.html)).
- `conf/resource`: `{"data-share": {"shares": [{"name": "...", "permission": {"rw": ["..."]}}]}}`
  (per the [resource acquisition docs](https://help.synology.com/developer-guide/resource_acquisition/resources.html))
  -- the exact wizard-name binding syntax is a best-effort
  reconstruction; verify on a real NAS.
- `wizard/install_uifile` + `upgrade_uifile`: ask for a shared-folder
  name if the app needs persistent user data.

See `packages/forgejo/README.md` and `packages/forgejo/src/`
for a complete worked example of this track.

## 6. Wire up CI: reuse the shared workflow, don't copy it

`.github/workflows/build-package.yml` is a **reusable** workflow
(`workflow_call`, inputs `package`, `version`, and `rev` -- the latter
optional, defaulting to `1`) that does the whole build → release →
publish → commit pipeline generically: checkout → detect + set up
whichever of Go/Node/corepack `build.requires` declares → run
`packages/<package>/build.sh --version <version> --rev <rev>` →
`gh release create <package>-v<version>-<rev> <spk> --title ...
--notes ...` → compute the deterministic asset download URL →
`python3 tools/spk_to_payload.py <spk> --link <url> --write-index
data/packages.json` → commit and push. The push auto-triggers the root
`deploy-static-site.yml` (it watches `data/**`) -- no separate deploy
step needed.

Adding a new app only needs one new entry in the `package` dropdown
of the single dispatcher workflow (`.github/workflows/build.yml`) --
no new workflow file, and no validation edit anywhere: validity is
derived from `packages/<app>/build.sh` existing (the reusable
workflow's first step checks that), so the dropdown above is the only
place packages are enumerated. (The dropdown has no blank default --
GitHub `choice` inputs without one preselect the first option -- so
its first option is a `-- select a package --` sentinel, which that
same check rejects since no such `build.sh` exists.)

```yaml
# in .github/workflows/build.yml, under on.workflow_dispatch.inputs.package.options:
          - <app>
```

`build.yml` passes the chosen value straight through to the reusable
workflow (`package: ${{ inputs.package }}`). If upstream's release
tag format differs (e.g. RustFS tags have no leading `v`), note it in
`build.yml`'s `version` input description, since that is the one place
per-package version hints used to live.

`build-package.yml` only sets up the toolchains a package actually
declares: it reads `packages/<app>/build.requires` (one directive
per line, e.g. `go` / `node`) and skips `setup-go`/`setup-node`/
`corepack enable` entirely when the file omits or doesn't list them --
so a prebuilt-binary app (step 1) needs no `build.requires` file at all.
Add one alongside `build.sh` listing whichever of `go`/`node` your build
needs (see `packages/forgejo/build.requires` /
`packages/gitea/build.requires`).

### Pinning a Go minimum per package

Write `go` as `go>=X.Y` when upstream's `go.mod` needs a newer Go than
the pipeline default (`DEFAULT_GO_VERSION` in `build-package.yml`, `1.26`):

```
go>=1.27
node
```

Do this whenever the upstream `go` directive exceeds the default.
`setup-go` pins `GOTOOLCHAIN=local`, so Go will **not** self-upgrade past
what was installed, and a toolchain older than the `go` directive makes
`make build` fail. Keep the floor in the package rather than raising the
global default, so one app needing a newer Go can't break the others (and
so a package that only needs an older one stays on it).

Bump your own line when upstream raises its directive again — that is the
only edit needed; `setup-go` picks the value up via the detection step.

Beware: the ldflag guard in your `build.sh` will report a too-old
toolchain as *"ldflag target ... does not exist ... upstream moved or
renamed it"*, because it resolves symbols with `go doc`, which cannot
load a module its toolchain is too old to build. If you write your own
guard, check the toolchain first — `packages/gitea/build.sh` shows the
pattern.

Only touch `build-package.yml` itself if the *generic* pipeline logic
needs to change for every app at once (e.g. adding support for a new
toolchain name, or changing `DEFAULT_GO_VERSION`).

## 7. Link it from the root README

Add `<app>` to the `packages/` bullet list in the root `README.md`,
pointing at `packages/<app>/README.md`.

## 8. Verify before triggering the real workflow

- `bash -n` on the new scripts.
- Dry-run the packaging logic with a stub binary (skip the real
  fetch/build) piped through `tools/spk_to_payload.py --write-index
  /tmp/check.json` then `tools/render_static_catalog.py`, and confirm
  the rendered `{"packages": [...]}` looks right for `arch=x86_64`.
- Confirm the upstream tag/release naming (`git ls-remote` or the app's
  releases API) matches what `--version` will produce.
- A full real fetch/compile can only be verified for real on an x86_64
  Linux host -- trust the actual GitHub Actions run for that part.

## Known simplifications to default to

Call out in the package's own README which of these you didn't apply:

- No package icon (Package Center shows a generic icon).
- x86_64 only, one manual `workflow_dispatch` build per version (no
  auto-update watcher for new upstream releases).
- **Minimal track only:** runs as root (no dedicated `conf/privilege`
  user), no bundled DSM install wizard (rely on the app's own first-run
  setup if it has one).
- **Production-grade track:** the `conf/resource` wizard-binding syntax
  and whether a pre-seeded config file actually suppresses the app's own
  first-run setup are both best-effort until confirmed on a real DSM7
  NAS -- say so explicitly rather than presenting them as verified.
