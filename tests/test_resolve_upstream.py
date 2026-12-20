import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
SCRIPT = REPO_ROOT / "scripts" / "resolve-upstream.py"
SCRATCH_SPOTIFY_INDEX = (
    REPO_ROOT.parent / "spotify-index.json"
)

PLATFORMS = [
    "windows64",
    "windowsarm64",
    "linux64",
    "linuxarm64",
    "macosarm64",
    "macosx64",
]


def make_version_entry(ver: str, channel: str = "stable", has_minimal: bool = True):
    files = [{"type": "minimal", "name": f"cef_binary_{ver}_linux64_minimal.tar.bz2"}] if has_minimal else [{"type": "standard"}]
    return {"cef_version": ver, "channel": channel, "files": files}


def build_index(per_platform_versions: dict) -> dict:
    return {p: {"versions": entries} for p, entries in per_platform_versions.items()}


def complete_release_assets(cef_version: str, platforms=PLATFORMS) -> list[str]:
    assets = []
    for plat in platforms:
        stem = f"cef_binary_{cef_version}_{plat}_minimal"
        assets.extend([f"{stem}.tar.bz2", f"{stem}.tar.bz2.sha256", f"{stem}.args.gn"])
    return assets


class ResolveUpstreamTests(unittest.TestCase):
    def run_resolver(
        self,
        current_version: str,
        build_revision: str,
        index_obj: dict,
        release_assets_by_tag: dict[str, list[str]],
    ) -> dict[str, str]:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            index_path = tmp_path / "index.json"
            releases_path = tmp_path / "releases.json"
            out_path = tmp_path / "github_output.txt"

            index_path.write_text(json.dumps(index_obj), encoding="utf-8")
            releases_path.write_text(json.dumps(release_assets_by_tag), encoding="utf-8")

            proc = subprocess.run(
                [
                    sys.executable,
                    str(SCRIPT),
                    "--platforms-manifest",
                    str(REPO_ROOT / "platforms.json"),
                    "--current-version",
                    current_version,
                    "--build-revision",
                    build_revision,
                    "--index-file",
                    str(index_path),
                    "--releases-file",
                    str(releases_path),
                    "--github-output",
                    str(out_path),
                ],
                capture_output=True,
                text=True,
            )
            self.assertEqual(
                proc.returncode,
                0,
                f"resolver failed:\nSTDOUT:\n{proc.stdout}\nSTDERR:\n{proc.stderr}",
            )
            parsed = {}
            for line in out_path.read_text(encoding="utf-8").splitlines():
                if "=" in line:
                    k, v = line.split("=", 1)
                    parsed[k] = v
            return parsed

    def test_ignores_backports_betas_legacy_versions_and_partial_uploads(self):
        v156_backport = "156.0.35+gee5e2fa+chromium-156.0.8078.149"
        v158_7 = "158.0.7+g8900448+chromium-158.0.8127.108"
        v158_8 = "158.0.8+g1111111+chromium-158.0.8127.120"
        v159_partial = "159.0.1+g2222222+chromium-159.0.8200.10"
        v160_beta = "160.0.1+g3333333+chromium-160.0.8300.1"
        legacy = "3.3683.1920.g9f41a27"

        per_plat = {}
        for p in PLATFORMS:
            entries = [
                # Backport uploaded most recently (listed first in index.json!)
                make_version_entry(v156_backport, "stable"),
                make_version_entry(v160_beta, "beta"),
                make_version_entry(legacy, "stable"),
                make_version_entry(v158_8, "stable"),
                make_version_entry(v158_7, "stable"),
            ]
            if p != "macosarm64":
                entries.insert(0, make_version_entry(v159_partial, "stable"))
            per_plat[p] = entries

        out = self.run_resolver(
            current_version=v158_7,
            build_revision="2",
            index_obj=build_index(per_plat),
            release_assets_by_tag={},
        )
        self.assertEqual(out["should_build"], "true")
        self.assertEqual(out["update_version_file"], "true")
        self.assertEqual(out["cef_version"], v158_8)
        self.assertEqual(out["build_revision"], "1")
        self.assertEqual(out["release_tag"], v158_8)
        self.assertEqual(out["platforms"], "all")

    def test_skips_when_current_release_revision_is_already_complete(self):
        v158_7 = "158.0.7+g8900448+chromium-158.0.8127.108"
        per_plat = {p: [make_version_entry(v158_7)] for p in PLATFORMS}
        tag = f"{v158_7}-r2"
        out = self.run_resolver(
            current_version=v158_7,
            build_revision="2",
            index_obj=build_index(per_plat),
            release_assets_by_tag={tag: complete_release_assets(v158_7)},
        )
        self.assertEqual(out["should_build"], "false")
        self.assertEqual(out["update_version_file"], "false")
        self.assertEqual(out["release_tag"], tag)

    def test_rebuilds_only_missing_platforms_when_release_is_incomplete(self):
        v158_7 = "158.0.7+g8900448+chromium-158.0.8127.108"
        per_plat = {p: [make_version_entry(v158_7)] for p in PLATFORMS}
        tag = f"{v158_7}-r2"
        present = [p for p in PLATFORMS if p not in ("windowsarm64", "macosx64")]
        out = self.run_resolver(
            current_version=v158_7,
            build_revision="2",
            index_obj=build_index(per_plat),
            release_assets_by_tag={tag: complete_release_assets(v158_7, present)},
        )
        self.assertEqual(out["should_build"], "true")
        self.assertEqual(out["update_version_file"], "false")
        self.assertEqual(out["cef_version"], v158_7)
        self.assertEqual(out["build_revision"], "2")
        self.assertEqual(out["release_tag"], tag)
        self.assertEqual(out["platforms"], "windowsarm64,macosx64")

    def test_never_downgrades_if_repo_version_is_ahead_of_index(self):
        v158_7 = "158.0.7+g8900448+chromium-158.0.8127.108"
        v158_9 = "158.0.9+g9999999+chromium-158.0.8127.140"
        per_plat = {p: [make_version_entry(v158_7)] for p in PLATFORMS}
        out = self.run_resolver(
            current_version=v158_9,
            build_revision="1",
            index_obj=build_index(per_plat),
            release_assets_by_tag={v158_9: complete_release_assets(v158_9)},
        )
        self.assertEqual(out["should_build"], "false")
        self.assertEqual(out["cef_version"], v158_9)

    @unittest.skipUnless(SCRATCH_SPOTIFY_INDEX.is_file(), "live spotify-index.json not present")
    def test_parses_real_spotify_index_snapshot(self):
        v158_7 = "158.0.7+g8900448+chromium-158.0.8127.108"
        with tempfile.TemporaryDirectory() as tmp:
            out_path = Path(tmp) / "out.txt"
            releases_path = Path(tmp) / "rel.json"
            releases_path.write_text("{}", encoding="utf-8")
            proc = subprocess.run(
                [
                    sys.executable,
                    str(SCRIPT),
                    "--platforms-manifest",
                    str(REPO_ROOT / "platforms.json"),
                    "--current-version",
                    "158.0.6+g23f1736+chromium-158.0.8127.89",
                    "--build-revision",
                    "1",
                    "--index-file",
                    str(SCRATCH_SPOTIFY_INDEX),
                    "--releases-file",
                    str(releases_path),
                    "--github-output",
                    str(out_path),
                ],
                capture_output=True,
                text=True,
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)
            text = out_path.read_text(encoding="utf-8")
            self.assertIn(f"cef_version={v158_7}", text)
            self.assertIn("should_build=true", text)
            self.assertIn("update_version_file=true", text)


if __name__ == "__main__":
    unittest.main()
