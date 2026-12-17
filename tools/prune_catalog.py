#!/usr/bin/env python3
"""Prune old versions from data/packages.json and GitHub Releases.

Every publish used to append to data/packages.json forever and keep its
GitHub Release (a ~50-110 MB .spk each) forever. The catalog renderer
(dsm_catalog.py) only ever serves the newest matching version per
package, so superseded entries/releases are pure growth.

Retention: keep the newest N versions (default 3) per package *and
variant group* (archs + os_min_build + os_max_build -- variants DSM
might pick differently are pruned independently).

    # Show the plan, change nothing:
    python3 tools/prune_catalog.py
    # Rewrite data/packages.json per the plan:
    python3 tools/prune_catalog.py --write
    # Also delete superseded GitHub Releases (needs `gh`):
    python3 tools/prune_catalog.py --write --delete-releases
    # Limit to one package (used by CI after publishing that package):
    python3 tools/prune_catalog.py --package forgejo --delete-releases

A release is never deleted if the kept catalog still links to it.
Releases newer than anything in the catalog (orphans from a publish
whose catalog push failed) participate in the newest-N ranking like
any other release, and kept orphans are reported as warnings.
"""

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_DATA = ROOT / "data" / "packages.json"
DEFAULT_KEEP = 3

_VERSION_SPLIT_RE = re.compile(r"(\d+)")


def version_key(version: str) -> list:
    """Natural-sort key so "1.10.0-2" > "1.9.0-1" and "16.0.0" < "16.0.0-1"."""
    key = []
    for part in _VERSION_SPLIT_RE.split(version):
        if not part:
            continue
        if part.isdigit():
            key.append((0, int(part), ""))
        else:
            key.append((1, 0, part))
    return key


def group_key(entry: dict):
    return (
        tuple(sorted(entry.get("archs") or [])),
        entry.get("os_min_build"),
        entry.get("os_max_build"),
    )


def plan_catalog_prune(catalog: dict, keep: int, only_package: str | None = None):
    """Return (planned_catalog, removed) where removed is [(package, version)]."""
    planned: dict[str, list[dict]] = {}
    removed: list[tuple[str, str]] = []
    for package, entries in catalog.items():
        if only_package is not None and package != only_package:
            planned[package] = list(entries)
            continue
        groups: dict = {}
        for entry in entries:
            groups.setdefault(group_key(entry), []).append(entry)
        kept: set[int] = set()
        for group in groups.values():
            newest_first = sorted(group, key=lambda e: version_key(e["version"]), reverse=True)
            for entry in newest_first[:keep]:
                kept.add(id(entry))
        planned[package] = []
        for entry in entries:
            if id(entry) in kept:
                planned[package].append(entry)
            else:
                removed.append((package, entry["version"]))
    return planned, removed


def parse_release_tag(tag: str, packages) -> tuple[str, str] | None:
    """Map a release tag '<package>-v<version>' back to (package, version)."""
    for package in sorted(packages, key=len, reverse=True):
        prefix = f"{package}-v"
        if tag.startswith(prefix):
            return package, tag[len(prefix):]
    return None


def plan_release_deletes(planned: dict, releases: list[dict], keep: int,
                         only_package: str | None = None):
    """Return (to_delete_tags, kept_orphan_tags).

    Keep set per package = releases the kept catalog links to, plus the
    newest `keep` releases by version (orphans included). Everything
    else for that package is slated for deletion. Drafts/prereleases
    are never touched.
    """
    catalog_tags = {
        package: {f"{package}-v{entry['version']}" for entry in entries}
        for package, entries in planned.items()
    }
    by_package: dict[str, list[tuple[str, str]]] = {}
    skipped: list[str] = []
    for release in releases:
        tag = release["tagName"]
        parsed = parse_release_tag(tag, planned.keys())
        if parsed is None:
            continue
        package, version = parsed
        if only_package is not None and package != only_package:
            continue
        if release.get("isDraft") or release.get("isPrerelease"):
            skipped.append(tag)
            continue
        by_package.setdefault(package, []).append((tag, version))

    to_delete: list[str] = []
    kept_orphans: list[str] = []
    for package, tagged in by_package.items():
        newest_first = sorted(
            (tag for tag, _ in tagged),
            key=lambda tag: version_key(tag[len(package) + 2:]),
            reverse=True,
        )
        keep_tags = catalog_tags.get(package, set()) | set(newest_first[:keep])
        for tag, _ in tagged:
            if tag in keep_tags:
                if tag not in catalog_tags.get(package, set()):
                    kept_orphans.append(tag)
            else:
                to_delete.append(tag)
    return sorted(to_delete), sorted(kept_orphans), sorted(skipped)


def list_releases(repo: str | None) -> list[dict]:
    cmd = ["gh", "release", "list", "--limit", "1000",
           "--json", "tagName,isDraft,isPrerelease"]
    if repo:
        cmd += ["--repo", repo]
    result = subprocess.run(cmd, capture_output=True, text=True)
    if result.returncode != 0:
        raise SystemExit(f"`{' '.join(cmd)}` failed:\n{result.stderr}")
    return json.loads(result.stdout)


def delete_release(tag: str, repo: str | None) -> bool:
    cmd = ["gh", "release", "delete", tag, "--yes", "--cleanup-tag"]
    if repo:
        cmd += ["--repo", repo]
    result = subprocess.run(cmd, capture_output=True, text=True)
    if result.returncode != 0:
        print(f"::error::Failed to delete release {tag}:\n{result.stderr}", file=sys.stderr)
        return False
    print(f"deleted release {tag}")
    return True


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--data", default=str(DEFAULT_DATA),
                        help="catalog index to prune (default: data/packages.json)")
    parser.add_argument("--keep", type=int, default=DEFAULT_KEEP,
                        help=f"newest versions to keep per package/variant (default: {DEFAULT_KEEP})")
    parser.add_argument("--package",
                        help="only prune this package (default: all packages)")
    parser.add_argument("--repo", help="GitHub repo for release operations (default: inferred by gh)")
    parser.add_argument("--write", action="store_true",
                        help="rewrite the catalog file per the plan (default: dry-run)")
    parser.add_argument("--delete-releases", action="store_true",
                        help="actually delete superseded releases (default: dry-run, print plan)")
    parser.add_argument("--list-releases", action="store_true",
                        help="include GitHub Releases in the plan (default: catalog only; "
                             "--delete-releases implies this)")
    args = parser.parse_args()

    if args.keep < 1:
        parser.error("--keep must be >= 1")

    data_path = Path(args.data)
    catalog = json.loads(data_path.read_text(encoding="utf-8"))
    planned, removed = plan_catalog_prune(catalog, args.keep, args.package)

    for package, version in removed:
        print(f"prune-catalog: {package} {version}")
    if not removed:
        print("prune-catalog: nothing to prune")

    if args.write and removed:
        planned_text = json.dumps(planned, indent=2) + "\n"
        if planned_text != data_path.read_text(encoding="utf-8"):
            data_path.write_text(planned_text, encoding="utf-8")
            print(f"wrote {data_path} (kept newest {args.keep} per package/variant)", file=sys.stderr)
    elif args.write:
        print(f"{data_path} already pruned -- nothing to write.", file=sys.stderr)

    if args.list_releases or args.delete_releases:
        releases = list_releases(args.repo)
        to_delete, kept_orphans, skipped = plan_release_deletes(
            planned, releases, args.keep, args.package)
        for tag in kept_orphans:
            print(f"::warning::Keeping release {tag} (newest {args.keep}) but it is not "
                  f"in the catalog -- its publish may not have landed in {data_path}.",
                  file=sys.stderr)
        for tag in skipped:
            print(f"skip-release (draft/prerelease): {tag}")
        for tag in to_delete:
            print(f"delete-release: {tag}")
        if not to_delete:
            print("delete-release: nothing to delete")
        if args.delete_releases:
            failures = [tag for tag in to_delete if not delete_release(tag, args.repo)]
            if failures:
                print(f"::error::Failed to delete {len(failures)} release(s): {', '.join(failures)}",
                      file=sys.stderr)
                sys.exit(1)


if __name__ == "__main__":
    main()
