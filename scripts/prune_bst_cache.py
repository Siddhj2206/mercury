#!/usr/bin/env python3
"""Prune the ghcr artifact cache down to what the image still needs.

The cache proxy (scripts/bst_ghcr_cache.py) tags each artifact pack with the
SHA-256 of its Remote Asset URI,
``urn:fdc:buildstream.build:2020:artifact:<project>/<normal-name>/<key>``.
This script reads ``bst show --format '%{name}||%{full-key}'`` output for the
image's whole closure, computes the tag of every live artifact, and deletes
package versions that carry no live tag and are older than --min-age-days.

Retention keeps the whole closure, not just what recent runs touched: a run
that finds the final image cached never pulls its inputs, so usage-based
expiry would delete inputs the next real change needs.

Usage:
  prune_bst_cache.py --keys KEYS [--keys KEYS ...] [--min-age-days 30] [--delete]

Without --delete it only reports. GITHUB_TOKEN must be able to list the
package's versions, and with --delete to delete them (delete:packages).
"""

from __future__ import annotations

import argparse
import datetime
import hashlib
import json
import os
import sys
import urllib.request

API = "https://api.github.com"
URI_PREFIX = "urn:fdc:buildstream.build:2020:artifact:"
# Junction file -> the project name its project.conf declares. Elements
# reached through nested junctions belong to the innermost one.
PROJECTS = {
    "freedesktop-sdk.bst": "freedesktop-sdk",
    "gnome-build-meta.bst": "gnome",
    "freedesktop-sdk-extra.bst": "freedesktop-sdk-extra",
}
LOCAL_PROJECT = "mercury"
# Refuse to delete when the live set looks wrong (a failed `bst show`) or
# when a run would remove most of the cache.
MIN_LIVE = 200
MAX_DELETE_FRACTION = 0.5


def artifact_uri(element: str, key: str) -> str:
    *junctions, path = element.split(":")
    project = PROJECTS[junctions[-1]] if junctions else LOCAL_PROJECT
    normal = path.removesuffix(".bst").replace("/", "-")
    return f"{URI_PREFIX}{project}/{normal}/{key}"


def tag_for(uri: str) -> str:
    return hashlib.sha256(uri.encode()).hexdigest()


def live_tags(lines: list[str]) -> set[str]:
    tags = set()
    for line in lines:
        if "||" not in line:
            continue
        element, key = (part.strip() for part in line.split("||", 1))
        if not key or set(key) == {"-"}:
            raise ValueError(f"{element} has no cache key; run bst show after loading every junction")
        tags.add(tag_for(artifact_uri(element, key)))
    return tags


def stale_versions(versions: list[dict], live: set[str], now: datetime.datetime,
                   min_age_days: int) -> list[dict]:
    cutoff = now - datetime.timedelta(days=min_age_days)
    stale = []
    for version in versions:
        tags = set(version.get("metadata", {}).get("container", {}).get("tags", []))
        updated = datetime.datetime.fromisoformat(version["updated_at"].replace("Z", "+00:00"))
        if updated < cutoff and not tags & live:
            stale.append(version)
    return stale


def api(method: str, path: str, token: str) -> tuple[object, dict]:
    request = urllib.request.Request(API + path, method=method, headers={
        "Authorization": f"Bearer {token}",
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
    })
    with urllib.request.urlopen(request, timeout=60) as response:
        body = response.read()
        return (json.loads(body) if body else None), dict(response.headers)


def list_versions(owner: str, package: str, token: str) -> list[dict]:
    versions, page = [], 1
    while True:
        batch, _ = api("GET", f"/orgs/{owner}/packages/container/{package}/versions"
                              f"?per_page=100&page={page}", token)
        if not batch:
            return versions
        versions.extend(batch)
        page += 1


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--keys", action="append", required=True,
                        help="bst show output with %%{name}||%%{full-key} lines (repeatable)")
    parser.add_argument("--owner", default="projectsolstice")
    parser.add_argument("--package", default="mercury-bst-cache")
    parser.add_argument("--min-age-days", type=int, default=30)
    parser.add_argument("--delete", action="store_true", help="delete; otherwise only report")
    args = parser.parse_args(argv)

    lines = []
    for path in args.keys:
        with open(path) as fh:
            lines.extend(fh.read().splitlines())
    live = live_tags(lines)
    if len(live) < MIN_LIVE:
        print(f"refusing: only {len(live)} live artifacts; is the bst show output complete?",
              file=sys.stderr)
        return 1

    token = os.environ["GITHUB_TOKEN"]
    versions = list_versions(args.owner, args.package, token)
    stale = stale_versions(versions, live, datetime.datetime.now(datetime.timezone.utc),
                           args.min_age_days)
    print(f"{len(live)} live artifacts, {len(versions)} package versions, "
          f"{len(stale)} stale (older than {args.min_age_days} days)")
    if versions and len(stale) / len(versions) > MAX_DELETE_FRACTION:
        print(f"refusing: would delete more than {MAX_DELETE_FRACTION:.0%} of the cache",
              file=sys.stderr)
        return 1
    for version in stale:
        tags = ",".join(version.get("metadata", {}).get("container", {}).get("tags", [])) or "untagged"
        print(f"{'delete' if args.delete else 'would delete'} {version['id']} {tags} {version['updated_at']}")
        if args.delete:
            api("DELETE", f"/orgs/{args.owner}/packages/container/{args.package}/versions/{version['id']}", token)
    return 0


if __name__ == "__main__":
    sys.exit(main())
