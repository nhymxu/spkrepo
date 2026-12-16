# packages/rustfs

Builds a DSM7 x86_64 `.spk` for [RustFS](https://github.com/rustfs/rustfs)
(S3-compatible object storage, the community successor to the archived
MinIO server) from upstream's official prebuilt binary. Scaffolding
(privilege, data-share resource, wizard, shared lifecycle scripts,
icon embedding, CI) follows `packages/forgejo/` and `packages/gitea/`;
the app-specific service shape follows SynoCommunity/spksrc's `minio`
and `garage` packages, researched below.

## Research: what SynoCommunity does, and what we took from it

`spk/minio/` (MinIO `RELEASE.2025-10-15T17-29-55Z`, rev 17) and
`spk/garage/` (Garage 2.5.0, rev 4) are the two S3 servers upstream
already packages. Both **build from source** (`cross/minio` via
cross-go, `cross/garage` via cross-rust) and both use the same DSM7
skeleton this repo vendors: dedicated `sc-<pkg>` service account,
wizard-chosen data shared folder bound through `conf/resource`,
`SVC_BACKGROUND=y` + `SVC_WRITE_PID=y`, and a `service_prestart` that
assembles the final command. Where they differ is credential handling,
because their servers are configured differently:

| | MinIO (spk/minio) | Garage (spk/garage) | RustFS (this package) |
|---|---|---|---|
| Config surface | env vars only | `garage.toml` file in the share | env vars only (no config file exists upstream) |
| Credentials | wizard root user/password → appended to `installer-variables`, re-exported in prestart; user-overridable `environment-variables` file in PKGVAR | generated at install (`openssl rand -hex 32` ×3) into the toml in the share; no wizard input | **wizard access/secret key** (MinIO-style) → templated into `${SYNOPKG_PKGVAR}/conf.ini`, re-exported in prestart from that one file |
| Data layout | share root passed as the server's single path argument (`.minio.sys` + buckets) | `<share>/garage/{meta,data}`, config alongside | `<share>/data/` as the single volume (`RUSTFS_VOLUMES`), config in PKGVAR |
| Ports | 9000 API + 9001 console (`ADMIN_PORT=9001`) | 3900–3904 (S3/RPC/web/admin/k2v) | **8630 API + 8631 console** — deliberately offset from the upstream/MinIO 9000/9001 defaults (forgejo/gitea-style per-package 8xxx ports) so both S3 servers can coexist on one NAS |
| Firewall | `src/minio.sc` FWPORTS file | `src/garage.sc` FWPORTS file | **none** — see below |

Deviations from both, and why:

- **Prebuilt musl binary instead of a source build.** `docs/add-new-app-guide.md`
  prefers prebuilt when upstream ships one, and RustFS ships official
  `linux-x86_64` assets on every release. The musl asset is a
  static-pie stripped executable (`rustfs --version` →
  `x86_64-unknown-linux-musl`), so it needs nothing from DSM's old
  glibc (the GNU asset would), and needs no Rust toolchain — the
  shared workflow only augments Go/Node, and a RustFS source build is
  by far the largest of the three. Cost: the binary is ~289 MB
  uncompressed, ~107 MB as an `.spk`, console UI included.
- **No well-known default credentials.** Without env vars RustFS
  silently falls back to `rustfsadmin`/`rustfsadmin`. MinIO has the
  same upstream fallback, but spksrc's wizard makes blank credentials
  impossible; we copy that hardening and go one step further —
  `service_prestart` *refuses to start* (empty `SERVICE_COMMAND`,
  message in the package log) if the keys are unset or still contain
  the `@placeholder@` markers from the seeded `conf.ini`.
- **One persisted config file.** MinIO keeps secrets in
  `installer-variables` (under `/var/packages/minio/etc`) plus an
  optional override file; this repo's forgejo/gitea convention is a
  single seeded config in PKGVAR (synced with `--ignore-existing`,
  so it survives upgrades). RustFS's env-only configuration maps
  onto that directly: `src/conf.ini` is a `KEY=VALUE` env file that
  `service_postinst` templates with the wizard values.
- **`SVC_WRITE_PID=y` is load-bearing.** Forgejo/Gitea pass `--pid`
  to their binary; RustFS's CLI has no such flag and the server does
  not daemonize or write a pidfile, so the harness must write it
  (exactly why MinIO/Garage set it).
- **Ports 8630/8631, not upstream's 9000/9001.** Forgejo (8620) and
  Gitea (8418) already take distinct 8xxx ports in this repo, so
  RustFS can sit next to SynoCommunity's `minio` on one NAS without
  either S3 server colliding. The cost: clients must use the 8630
  endpoint explicitly (upstream docs assume 9000).
- **No `.sc` firewall file.** Both spksrc packages ship one, but the
  vendored `installer.dsm7` only defines `FWPORTS_FILE` and never
  uses it, and forgejo/gitea ship none. If the DSM firewall is
  enabled, add allow rules for TCP 8630/8631 on the package manually.
- **No DSM decimal shortcut.** Neither do forgejo/gitea; the console
  is at `http://<nas>:8631/` (302 → `/rustfs/console/`).

## Topology: single node, single disk

The package runs RustFS in its SNSD mode: one volume
(`<share>/data`, holding `.rustfs.sys/` plus buckets), **no erasure
coding and no redundancy** — if that share's volume dies, the data
dies with it. That is the honest single-NAS deployment (same as
running MinIO standalone on one path), suitable for backups targets,
homelab S3, and CI caches. Treat the share like any other NAS data:
back it up elsewhere. Multi-node/multi-disk volumes
(`RUSTFS_VOLUMES` accepts several paths or `node{1...4}` endpoints)
are still *configurable* by editing `conf.ini`, but nothing in the
wizard or `service_prestart` sets them up.

## Build locally

No toolchain, no `build.requires`: the build downloads upstream's
zip, verifies it when the release publishes `SHA256SUMS` (it does as
of 1.0.7), and repackages. It never executes the binary, so it also
works on macOS as a dry run (CI is the real x86_64 Linux build):

```bash
packages/rustfs/build.sh --version 1.0.7
# -> packages/rustfs/dist/rustfs-1.0.7-1-x86_64.spk (~107 MB)
```

Upstream naming quirk, verified against the 1.0.7 release: the git
**tag has no `v` prefix** (`1.0.7`) while the asset does
(`rustfs-linux-x86_64-musl-v${VERSION}.zip`, one `rustfs` file at
the zip root). `--version` is the bare tag. `--rev N` bumps only the
package revision; `--os-min-ver`/`--out` work as in the other
packages.

## First run

1. Install wizard: shared-folder name (default `rustfs-share`) plus
   root access/secret keys (no defaults offered — generate the
   secret with `openssl rand -hex 24`). Both validators exclude
   characters that would corrupt the env file or the install-time
   `sed` (`" ' \` $ | & \` and whitespace in the secret; `/` in the
   access key breaks S3 SigV4 credential scope).
2. `service_postinst` templates `/var/packages/rustfs/var/conf.ini`
   (chmod 600) and creates `<share>/data`.
3. On every start, `service_prestart` reloads `SHARE_PATH` from
   `installer-variables`, exports `conf.ini`, applies defaults
   (`:8630`, `:8631`, console enabled, logs to `var/logs/`), and runs
   `bin/rustfs server` with volumes from `RUSTFS_VOLUMES`.
4. S3 API: `http://<nas>:8630` · Console: `http://<nas>:8631/`
   (use clients in **path-style** addressing — with no
   `RUSTFS_SERVER_DOMAINS` set, RustFS only routes path-style
   requests, e.g. `aws --endpoint-url http://<nas>:8630 s3 ls` needs
   `AWS_DEFAULTS`/`s3 = {addressing_style = path}` depending on CLI
   version; rclone `provider = Other` with the endpoint set works).

**Rotating credentials:** stop the package, edit
`/var/packages/rustfs/var/conf.ini`, start it — the same workflow
SynoCommunity documents for MinIO. There is no other credential
store; console-created users/buckets live in the data volume.

## CI: build, release, publish

`.github/workflows/build.yml` (`workflow_dispatch`, inputs `package`
-- a dropdown -- plus `version` and `rev`, the latter defaulting to
`1`) calls the shared reusable workflow
`.github/workflows/build-package.yml` with the selected `package`
(`rustfs` here) — same build → release → `tools/spk_to_payload.py
--write-index data/packages.json` → commit pipeline documented in
`packages/forgejo/README.md`. Because there is no `build.requires`,
the Go/Node setup steps are skipped entirely.

## Verified vs. unverified

Verified off-NAS (2026-12-15, against upstream 1.0.7):

- Release asset URL/tag naming, zip layout (single root `rustfs`),
  `SHA256SUMS` format and hash, `static-pie` musl target (`file`,
  `rustfs --version`).
- The binary run under `docker --platform linux/amd64` (qemu) with
  the env mechanism this package uses (the test container bound
  upstream's default 9000/9001; the package defaults 8630/8631 are
  the same env values with different numbers): API returns S3
  `AccessDenied` XML unauthenticated, `/health` and
  `/minio/health/live` return 200, console GET returns
  302 → `/rustfs/console/` 200, and the volume gains `.rustfs.sys/`.
- `service_postinst` templating and `service_prestart` export/refusal
  logic simulated on GNU/Linux sh (sed/mkdir/stat semantics as on DSM):
  correct `SERVICE_COMMAND`, dirs created, placeholders refused.
- A full local `.spk` build (107 MB) and the catalog pipeline
  (`spk_to_payload.py` → temp index → `render_static_catalog.py`)
  render `rustfs 1.0.7-1` correctly for `x86_64`/64570.

Still unverified — **this package has never run on a DSM7 NAS**:

- Whether DSM's `data-share` resource worker + `installer-variables`
  round-trip `SHARE_PATH` into `service_prestart` exactly as
  simulated (forgejo/gitea prove the same mechanics on this NAS
  family, but their data path is baked into the binary/conf, ours is
  re-derived at every start — with the `conf.ini` absolute
  `RUSTFS_VOLUMES` as a second, independent source).
- Upgrade behaviour beyond "conf.ini and the share survive"
  (both are outside the replaced package tree; `--ignore-existing`
  sync additionally protects a hand-edited `conf.ini`).
- DSM firewall prompts (no `.sc`, by design above).

## Known simplifications

- x86_64 only; one manual `workflow_dispatch` build per version, no
  auto-update watcher for new upstream RustFS releases.
- Ports are 8630 (API) / 8631 (console) instead of upstream's
  9000/9001, following this repo's per-package port pattern
  (forgejo 8620, gitea 8418): RustFS and SynoCommunity's `minio` can
  be installed on one NAS at once without a clash, at the cost that
  clients and upstream doc examples must use the 8630 endpoint
  explicitly. Changeable in `conf.ini`.
- Single-disk topology only (see above); no TLS (`RUSTFS_TLS_PATH`
  unset — terminate TLS in front of the NAS or accept LAN-only HTTP).
- `LOG_FILE` stays the DSM harness log (`var/rustfs.log`); RustFS's
  own observability logs additionally go to `var/logs/` because
  `RUSTFS_OBS_LOG_DIRECTORY` is set in the seeded `conf.ini`.
