#!/usr/bin/env python3
"""Resolves the latest stable upstream CEF version across all target platforms.

Avoids two upstream Spotify index.json pitfalls:
1. `versions` is ordered by upload timestamp rather than semver, so maintenance
   backports on older branches (e.g. 156.0.35) appear above 158.0.7.
2. Legacy CEF 3.x entries use `3.3683.1920.g9f41a27` format instead of
   `<semver>+g<sha>+chromium-<ver>`, and new releases may populate platforms
   incrementally over several hours.

Also inspects the target GitHub Release (`<CEF_VERSION>` or `<CEF_VERSION>-r<N>`)
so scheduled runs self-heal any missing platform archive without rebuilding
already-published platforms.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

SPOTIFY_INDEX_URL = "https://cef-builds.spotifycdn.com/index.json"
CEF_VERSION_RE = re.compile(
    r"^([0-9]+\.[0-9]+\.[0-9]+)\+g[0-9a-f]+\+chromium-([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)$"
)


def parse_version_key(cef_version: str) -> tuple[tuple[int, ...], tuple[int, ...]] | None:
    match = CEF_VERSION_RE.match(cef_version.strip())
    if not match:
        return None
    cef_semver = tuple(int(part) for part in match.group(1).split("."))
    chromium_ver = tuple(int(part) for part in match.group(2).split("."))
    return (cef_semver, chromium_ver)


def compute_release_tag(cef_version: str, build_revision: int) -> str:
    if build_revision <= 1:
        return cef_version
    return f"{cef_version}-r{build_revision}"


def fetch_json_with_retry(url: str, headers: dict[str, str], retries: int = 3) -> object:
    last_err: Exception | None = None
    for attempt in range(1, retries + 1):
        try:
            req = urllib.request.Request(url, headers=headers)
            with urllib.request.urlopen(req, timeout=45) as resp:
                return json.load(resp)
        except Exception as err:  # noqa: BLE001
            last_err = err
            if attempt < retries:
                time.sleep(attempt * 5)
    raise RuntimeError(f"Failed to fetch {url} after {retries} attempts: {last_err}")


def load_spotify_index(index_file: str | None, index_url: str) -> dict:
    if index_file:
        return json.loads(Path(index_file).read_text(encoding="utf-8"))
    data = fetch_json_with_retry(
        index_url,
        headers={"User-Agent": "vetra-cef-builds-resolver/1.0"},
    )
    if not isinstance(data, dict):
        raise RuntimeError("Upstream Spotify index.json root is not a JSON object")
    return data


def load_release_assets(
    release_tag: str,
    releases_file: str | None,
    github_repo: str | None,
    github_token: str | None,
) -> set[str]:
    if releases_file:
        mapping = json.loads(Path(releases_file).read_text(encoding="utf-8"))
        return set(mapping.get(release_tag, []))

    if not github_repo:
        return set()

    encoded_tag = urllib.parse.quote(release_tag, safe="")
    api_url = f"https://api.github.com/repos/{github_repo}/releases/tags/{encoded_tag}"
    headers = {
        "Accept": "application/vnd.github+json",
        "User-Agent": "vetra-cef-builds-resolver/1.0",
    }
    if github_token:
        headers["Authorization"] = f"Bearer {github_token}"

    req = urllib.request.Request(api_url, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            rel = json.load(resp)
    except urllib.error.HTTPError as err:
        if err.code == 404:
            return set()
        raise

    if rel.get("draft"):
        return set()
    return {asset["name"] for asset in rel.get("assets", []) if "name" in asset}


def resolve_latest_common_stable(index_data: dict, platforms: list[str]) -> str:
    common_versions: set[str] | None = None
    version_keys: dict[str, tuple[tuple[int, ...], tuple[int, ...]]] = {}

    for platform in platforms:
        plat_obj = index_data.get(platform)
        if not isinstance(plat_obj, dict):
            raise RuntimeError(f"Platform '{platform}' missing from upstream index.json")
        plat_versions: set[str] = set()
        for entry in plat_obj.get("versions", []):
            if entry.get("channel") != "stable":
                continue
            ver = entry.get("cef_version", "").strip()
            key = parse_version_key(ver)
            if key is None:
                continue
            files = entry.get("files", [])
            if not any(isinstance(f, dict) and f.get("type") == "minimal" for f in files):
                continue
            plat_versions.add(ver)
            version_keys[ver] = key

        common_versions = (
            plat_versions if common_versions is None else (common_versions & plat_versions)
        )

    if not common_versions:
        raise RuntimeError("No common stable minimal CEF version found across target platforms")

    return max(common_versions, key=lambda v: version_keys[v])


def missing_platforms_for_release(
    cef_version: str, platforms: list[str], existing_assets: set[str]
) -> list[str]:
    missing: list[str] = []
    for platform in platforms:
        stem = f"cef_binary_{cef_version}_{platform}_minimal"
        required = {
            f"{stem}.tar.bz2",
            f"{stem}.tar.bz2.sha256",
            f"{stem}.args.gn",
        }
        if not required.issubset(existing_assets):
            missing.append(platform)
    return missing


def main() -> int:
    root = Path(__file__).resolve().parents[1]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--platforms-manifest",
        default=str(root / "platforms.json"),
    )
    parser.add_argument("--current-version", default=None)
    parser.add_argument("--build-revision", default=None)
    parser.add_argument("--index-url", default=SPOTIFY_INDEX_URL)
    parser.add_argument("--index-file", default=None)
    parser.add_argument("--releases-file", default=None)
    parser.add_argument("--repo", default=os.environ.get("GITHUB_REPOSITORY"))
    parser.add_argument("--github-output", default=os.environ.get("GITHUB_OUTPUT"))
    args = parser.parse_args()

    platforms = list(
        json.loads(Path(args.platforms_manifest).read_text(encoding="utf-8")).keys()
    )
    if not platforms:
        raise RuntimeError("platforms.json contains no platforms")

    current_version = (
        args.current_version
        if args.current_version is not None
        else (root / "CEF_VERSION").read_text(encoding="utf-8").strip()
    )
    current_key = parse_version_key(current_version)
    if current_key is None:
        raise RuntimeError(f"Invalid current CEF_VERSION: {current_version!r}")

    if args.build_revision is not None:
        raw_rev = args.build_revision.strip()
    elif (root / "BUILD_REVISION").is_file():
        raw_rev = (root / "BUILD_REVISION").read_text(encoding="utf-8").strip()
    else:
        raw_rev = "1"
    current_revision = int(raw_rev or "1")
    if current_revision < 1:
        raise RuntimeError(f"BUILD_REVISION must be >= 1, got {current_revision}")

    index_data = load_spotify_index(args.index_file, args.index_url)
    upstream_latest = resolve_latest_common_stable(index_data, platforms)
    upstream_key = parse_version_key(upstream_latest)
    assert upstream_key is not None

    if upstream_key > current_key:
        target_version = upstream_latest
        target_revision = 1
        update_version_file = True
        print(f"New upstream stable CEF detected: {current_version} -> {target_version}")
    else:
        target_version = current_version
        target_revision = current_revision
        update_version_file = False
        print(
            f"Current CEF_VERSION {current_version} (r{current_revision}) is up to date "
            f"(upstream latest: {upstream_latest})"
        )

    release_tag = compute_release_tag(target_version, target_revision)
    token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")
    existing_assets = load_release_assets(
        release_tag=release_tag,
        releases_file=args.releases_file,
        github_repo=args.repo,
        github_token=token,
    )
    missing = missing_platforms_for_release(target_version, platforms, existing_assets)

    if not missing and not update_version_file:
        should_build = False
        platforms_arg = ""
        print(f"Release {release_tag} already has all {len(platforms)} platform distributions.")
    else:
        should_build = True
        platforms_arg = "all" if len(missing) == len(platforms) else ",".join(missing)
        print(f"Scheduling build for {release_tag} on platforms: {platforms_arg}")

    outputs = {
        "should_build": "true" if should_build else "false",
        "update_version_file": "true" if update_version_file else "false",
        "cef_version": target_version,
        "build_revision": str(target_revision),
        "release_tag": release_tag,
        "platforms": platforms_arg,
    }

    if args.github_output:
        with Path(args.github_output).open("a", encoding="utf-8") as fh:
            for key, value in outputs.items():
                fh.write(f"{key}={value}\n")
    else:
        for key, value in outputs.items():
            print(f"{key}={value}")

    return 0


if __name__ == "__main__":
    sys.exit(main())
