<p align="center">
  <img src="https://raw.githubusercontent.com/vetra-browser/.github/main/assets/logo.svg" width="84" height="84" alt="Vetra Logo" />
</p>

<h1 align="center">vetra-browser / cef-builds</h1>

<p align="center">
  <strong>First-party minimal Chromium Embedded Framework (CEF) distributions built from upstream source with H.264, AAC &amp; HEVC support and GitHub SLSA build provenance.</strong>
</p>

---

## Why This Repository Exists

Official prebuilt archives on `cef-builds.spotifycdn.com` compile Chromium with `proprietary_codecs=false`, stripping H.264 (`avc1`), AAC (`mp4a`), and HEVC (`hvc1`/`hev1`) decoders at compile time and breaking Media Source Extensions (MSE) playback on live streaming platforms such as Twitch (`Error #4000`).

This repository builds clean, reproducible minimal **CEF** binary distributions directly from official [`chromiumembedded/cef`](https://github.com/chromiumembedded/cef) and Google Chromium sources on isolated GitHub-hosted runners (`windows-2025`, `ubuntu-24.04`, `xcode-27`) with:

```gn
is_official_build = true
proprietary_codecs = true
ffmpeg_branding = "Chrome"
symbol_level = 0
```

Zero custom C++ patches are applied on top of upstream CEF/Chromium.

## Supported Targets

| Platform | Target Triple | GitHub Runner | Notes |
| :--- | :--- | :--- | :--- |
| `windows64` | `x86_64-pc-windows-msvc` | `windows-2025` | ThinLTO + PGO official Release build |
| `windowsarm64` | `aarch64-pc-windows-msvc` | `windows-2025` | Cross-compiled Release build |
| `linux64` | `x86_64-unknown-linux-gnu` | `ubuntu-24.04` | Debian sysroot + ThinLTO + PGO Release build |
| `linuxarm64` | `aarch64-unknown-linux-gnu` | `ubuntu-24.04` | Cross-compiled Debian sysroot Release build |
| `macosarm64` | `aarch64-apple-darwin` | `xcode-27` | Apple Silicon ThinLTO + PGO Release build |
| `macosx64` | `x86_64-apple-darwin` | `xcode-27` | Cross-compiled Intel macOS ThinLTO + PGO Release build |

Each platform publishes its distribution to GitHub Releases immediately upon completing compilation:

- `cef_binary_<CEF_VERSION>_<platform>_minimal.tar.bz2`
- `cef_binary_<CEF_VERSION>_<platform>_minimal.tar.bz2.sha256`
- `cef_binary_<CEF_VERSION>_<platform>_minimal.args.gn`

## Supply-Chain Security & SLSA Verification

1. **Isolated GitHub-hosted builds only** — archives are produced exclusively inside public GitHub Actions runs via `.github/workflows/build.yml`, never uploaded from developer workstations.
2. **Cryptographic SLSA Build Provenance** — every published `.tar.bz2` archive is signed using [`actions/attest-build-provenance`](https://github.com/actions/attest-build-provenance) via GitHub's Sigstore OIDC identity. Verify any downloaded archive with the GitHub CLI:
   ```bash
   gh attestation verify cef_binary_<version>_<platform>_minimal.tar.bz2 --repo vetra-browser/cef-builds
   ```
3. **Compile-time codec assertions** — the build pipeline asserts both before (`gn gen` ninja graph) and after compilation (`obj/third_party/ffmpeg`) that `libavcodec/h264dec` and `libavcodec/aac/aacdec_float` were compiled into FFmpeg.
4. **Git-pinned SHA-256 in Vetra** — Vetra's workspace `download-cef` crate pins exact 64-character SHA-256 digests for all 6 platforms in git and fails closed on any unpinned version or hash mismatch.

## How Multi-Stage Builds Work on 6-Hour Runners

A clean Chromium + CEF build requires ~8–19 hours depending on target architecture, exceeding GitHub Actions' 6-hour single-job timeout. `.github/workflows/build-platform.yml` chains sequential 5-hour compilation slices (`build-01` .. `build-16`):

1. `build-01` fetches upstream `automate-git.py`, checks out the exact CEF commit and matching Chromium tag (without git history), rehydrates cached object files from the previous build of the same Chromium branch when toolchains match, generates GN files, and runs `ninja` for up to 300 minutes.
2. If `ninja` is still running at minute 300, the job cleanly stops `ninja`, streams the workspace into `zstd`-compressed 1 GB chunks (`--remove-files` so source + archive never double disk usage), and hands off to `build-02` (and subsequent slices as needed).
3. As soon as `ninja` finishes, that slice verifies compiled FFmpeg codec objects, packages `minimal.tar.bz2`, caches compiled object files for fast future point-release builds, signs the SLSA attestation, and publishes the assets straight to the GitHub Release.

## Triggering a New CEF Version Build

1. Update `CEF_VERSION` (format: `<cef_semver>+g<cef_commit>+chromium-<chromium_version>`, matching the `+158.x.y` version required by `cef-dll-sys`) and push to `main` — or pass `cef_version` directly via **Actions &rarr; Build CEF &rarr; Run workflow**.
2. Once the workflow publishes and attests the 6 platform archives, verify provenance with `gh attestation verify` and update `PINNED_CEF_RELEASES` in Vetra's `crates/download-cef/src/lib.rs`.

## Patent Notice

H.264, AAC, and HEVC technologies may be covered by third-party patents in various jurisdictions. Downstream distributors of compiled binaries are solely responsible for determining and complying with any patent licensing obligations applicable to their distribution.
