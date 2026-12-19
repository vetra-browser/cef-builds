#!/usr/bin/env bash
# First-party Vetra CEF minimal distribution builder.
#
# Pulls official upstream `chromiumembedded/cef` and Google Chromium sources via
# CEF's `automate-git.py`, compiles minimal Release distributions with proprietary
# media codecs enabled (`proprietary_codecs=true`, `ffmpeg_branding="Chrome"` for
# H.264, AAC, and HEVC MSE playback), verifies compiled FFmpeg codec objects, and
# packages `cef_binary_<version>_<platform>_minimal.tar.bz2`.
#
# Compatible with Bash 3.2+ (macOS, Ubuntu, Windows Git Bash).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE_DIR="${RUNNER_TEMP:-/tmp}/cef-state"
DIST_DIR="${RUNNER_TEMP:-/tmp}/cef-distrib"
OBJECTS_DIR="${RUNNER_TEMP:-/tmp}/cef-objects"

# Chromium test fixtures unused by CEF targets; pruned after `gn gen` when safe.
PRUNE_DIRS="third_party/blink/web_tests chrome/test/data content/test/data"

# FFmpeg decoder units compiled exclusively under `ffmpeg_branding="Chrome"`.
CODEC_SOURCES="libavcodec/h264dec.c libavcodec/aac/aacdec_float.c"

emit_output() {
  echo "$1"
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    echo "$1" >> "$GITHUB_OUTPUT"
  fi
}

fail() {
  echo "::error::$*" >&2
  exit 1
}

sha256() {
  if command -v shasum > /dev/null; then
    shasum -a 256 "$@"
  else
    sha256sum "$@"
  fi
}

tar_cmd() {
  if command -v gtar > /dev/null; then
    gtar "$@"
  else
    tar "$@"
  fi
}

load_version() {
  local pattern='^[0-9]+\.[0-9]+\.[0-9]+\+g[0-9a-f]+\+chromium-[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' commit
  CEF_VERSION="${CEF_VERSION:-$(tr -d '[:space:]' < "$ROOT/CEF_VERSION")}"
  [[ $CEF_VERSION =~ $pattern ]] ||
    fail "Invalid CEF_VERSION '$CEF_VERSION' (expected '<cef>+g<sha>+chromium-<major.minor.branch.patch>')."
  CHROMIUM_VERSION="${CEF_VERSION##*+chromium-}"
  CEF_BRANCH="${CEF_BRANCH:-$(echo "$CHROMIUM_VERSION" | cut -d. -f3)}"
  commit="${CEF_VERSION#*+g}"
  CEF_COMMIT="${CEF_COMMIT:-${commit%%+*}}"
}

PY=python3
BUILD_TARGETS=(cefclient)

platform_prepare() { :; }
platform_after_checkout() { :; }
platform_gn_defines() { :; }
platform_stop_build() { :; }
platform_restore_failed() { return 1; }
platform_cpus() { getconf _NPROCESSORS_ONLN; }
platform_toolchain_key() { :; }

load_platform() {
  local file var
  [[ -n "${PLATFORM:-}" ]] || fail "PLATFORM environment variable is required."
  file="$ROOT/scripts/platforms/$PLATFORM.sh"
  [[ -f "$file" ]] || fail "Unsupported platform '$PLATFORM' (missing scripts/platforms/$PLATFORM.sh)."
  source "$file"
  for var in ARCH_FLAG OUT_CONFIG ARCH_ENV WORK; do
    [[ -n "${!var:-}" ]] || fail "Platform config $PLATFORM.sh did not define $var."
  done
  SRC="$WORK/chromium/src"
  OUT="$SRC/out/$OUT_CONFIG"
  NINJA="$SRC/third_party/ninja/ninja"
  DIST_NAME="cef_binary_${CEF_VERSION}_${PLATFORM}_minimal"
  OBJECTS_NAME="cef-objects-$PLATFORM-$CEF_BRANCH"
  export PATH="$WORK/depot_tools:$PATH"
}

disk_status() {
  df -h "$(dirname "$WORK")" | awk 'NR == 2 { print $4 " free of " $2 }'
}

gn_defines() {
  local defines="is_official_build=true proprietary_codecs=true ffmpeg_branding=Chrome symbol_level=0 treat_warnings_as_errors=false"
  local extra
  extra="$(platform_gn_defines)"
  if [[ -n "$extra" ]]; then
    defines="$defines $extra"
  fi
  if [[ "${CEF_PGO:-true}" != true ]]; then
    defines="$defines chrome_pgo_phase=0"
  fi
  echo "$defines${GN_DEFINES_EXTRA:+ $GN_DEFINES_EXTRA}"
}

print_config() {
  echo "CEF_VERSION: $CEF_VERSION"
  echo "CEF_BRANCH:  $CEF_BRANCH"
  echo "CEF_COMMIT:  $CEF_COMMIT"
  echo "PLATFORM:    $PLATFORM"
  echo "WORKSPACE:   $WORK"
  echo "OUT_DIR:     $OUT"
  echo "TARGETS:     ${BUILD_TARGETS[*]}"
  echo "ARCHIVE:     $DIST_NAME.tar.bz2"
  echo "GN_DEFINES:  $(gn_defines)"
}

prepare() {
  echo "Disk before prepare: $(disk_status)"
  platform_prepare
  echo "Disk after prepare:  $(disk_status)"
}

toolchain_key() {
  local sysroots="$SRC/build/linux/sysroot_scripts/sysroots.json"
  echo "branch $CEF_BRANCH"
  grep -hE '^(CLANG|RUST)_(SUB_)?REVISION =' \
    "$SRC/tools/clang/scripts/update.py" "$SRC/tools/rust/update_rust.py" || true
  grep -E "^  '(libcxx|libcxxabi|libunwind|llvm_libc)_revision'" "$SRC/DEPS" || true
  if [[ -f "$sysroots" ]]; then
    echo "sysroots $(sha256 < "$sysroots" | cut -d' ' -f1)"
  fi
  platform_toolchain_key
}

pack_chunked() {
  local out_dir="$1" stem="$2" parent="$3" name="$4"
  local whole="$out_dir/$stem.tar.zst"
  tar_cmd -C "$parent" --remove-files -cf - "$name" |
    zstd -q -T0 -10 --long=27 -o "$whole"
  split -b 1024m "$whole" "$whole.part-"
  rm -f "$whole"
}

unpack_chunked() {
  local in_dir="$1" stem="$2" dest="$3"
  local whole="$in_dir/$stem.tar.zst" part rc=0 errors
  errors="$(mktemp)"
  (cd "$in_dir" && sha256 -c SHA256SUMS) || return 1
  mkdir -p "$dest"
  rm -f "$whole"
  for part in "$whole".part-*; do
    cat "$part" >> "$whole" || return 1
    rm -f "$part"
  done
  zstd -d -q --long=27 -c "$whole" | tar_cmd -C "$dest" -xf - 2> "$errors" || rc=$?
  rm -f "$whole"
  cat "$errors" >&2
  if (( rc != 0 )); then
    platform_restore_failed "$errors" "$dest" || {
      echo "tar extraction failed (exit $rc)." >&2
      return 1
    }
  fi
}

restore_objects() {
  if [[ ! -f "$OBJECTS_DIR/SHA256SUMS" ]]; then
    echo "No cached object files from prior build on branch $CEF_BRANCH; performing full build."
    return 1
  fi
  if [[ "$(cat "$OBJECTS_DIR/toolchain.txt")" != "$(toolchain_key)" ]]; then
    echo "::warning::Toolchain changed since cached object snapshot; performing clean build."
    diff "$OBJECTS_DIR/toolchain.txt" <(toolchain_key) || true
    rm -rf "$OBJECTS_DIR"
    return 1
  fi
  rm -rf "$OUT"
  if ! unpack_chunked "$OBJECTS_DIR" objects "$SRC/out" || [[ ! -f "$OUT/build.ninja" ]]; then
    echo "::warning::Cached object snapshot could not be unpacked; performing clean build."
    rm -rf "$OUT" "$OBJECTS_DIR"
    return 1
  fi
  echo "Restored cached object directory ($OUT). Disk: $(disk_status)"
}

check_configured_codecs() {
  local source
  for source in $CODEC_SOURCES; do
    grep -rqsF --include='*.ninja' "third_party/ffmpeg/$source" "$OUT/obj/third_party/ffmpeg" ||
      fail "GN build graph does not include third_party/ffmpeg/$source — proprietary codecs are missing."
    echo "Verified in GN ninja graph: $source"
  done
}

check_codecs() {
  local objects="$OUT/obj/third_party/ffmpeg" source name ext found
  [[ -d "$objects" ]] || fail "Missing $objects — FFmpeg was not compiled."
  for source in $CODEC_SOURCES; do
    name="$(basename "$source" .c)"
    found=""
    for ext in "$name.o" "$name.obj"; do
      found="$(find "$objects" -name "$ext" | head -n 1)"
      if [[ -n "$found" ]]; then
        break
      fi
    done
    [[ -n "$found" ]] || fail "Compiled FFmpeg object for $source not found — proprietary decoders missing."
    echo "Verified compiled codec object: ${found#"$OUT/"}"
  done
}

prune_unused_test_trees() {
  local trash="$WORK/pruned" dir
  mkdir -p "$trash"
  for dir in $PRUNE_DIRS; do
    [[ -d "$SRC/$dir" ]] || continue
    if grep -qF "../../$dir/" "$OUT/build.ninja.d"; then
      echo "Retaining $dir (referenced by build.ninja.d)"
      continue
    fi
    mkdir -p "$trash/$(dirname "$dir")"
    mv "$SRC/$dir" "$trash/$dir"
  done
  if "$NINJA" -C "$OUT" -n "${BUILD_TARGETS[@]}" > /dev/null; then
    rm -rf "$trash"
    return
  fi
  echo "::warning::Dry-run ninja required pruned test directories; restoring."
  for dir in $PRUNE_DIRS; do
    if [[ -d "$trash/$dir" ]]; then
      mv "$trash/$dir" "$SRC/$dir"
    fi
  done
  rm -rf "$trash"
}

report_ninja_plan() {
  local plan="${RUNNER_TEMP:-/tmp}/ninja-plan.txt" steps
  "$NINJA" -C "$OUT" -n "${BUILD_TARGETS[@]}" > "$plan"
  steps="$(grep -c '^\[' "$plan" || true)"
  echo "Ninja build plan: $steps step(s) for ${BUILD_TARGETS[*]}"
  grep '^\[' "$plan" | head -n 30 || true
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    echo "- **$PLATFORM**: **$steps** Ninja steps scheduled (\`${BUILD_TARGETS[*]}\`)" >> "$GITHUB_STEP_SUMMARY"
  fi
}

fetch() {
  local pgo="" actual reused_objects=false
  echo "Fetching official CEF $CEF_VERSION ($PLATFORM, branch $CEF_BRANCH, commit $CEF_COMMIT)"
  mkdir -p "$WORK"
  curl -fsSL -o "$WORK/automate-git.py" \
    "https://raw.githubusercontent.com/chromiumembedded/cef/$CEF_BRANCH/tools/automate/automate-git.py"

  if [[ "${CEF_PGO:-true}" == true ]]; then
    pgo="--with-pgo-profiles"
  fi
  # shellcheck disable=SC2086
  "$PY" "$WORK/automate-git.py" \
    --download-dir="$WORK" \
    --depot-tools-dir="$WORK/depot_tools" \
    --branch="$CEF_BRANCH" \
    --checkout="$CEF_COMMIT" \
    --no-chromium-history \
    $pgo \
    "$ARCH_FLAG" \
    --no-debug-build \
    --no-build \
    --no-distrib
  rm -rf "$WORK/cef"

  actual="$("$PY" "$SRC/cef/tools/cef_version.py" current | tr -d '\r')"
  [[ "$actual" == "$CEF_VERSION" ]] ||
    fail "Checked out CEF version '$actual' does not match expected '$CEF_VERSION'."

  platform_after_checkout

  if restore_objects; then
    reused_objects=true
  fi

  (
    cd "$SRC/cef" &&
    env GN_DEFINES="$(gn_defines)" GN_OUT_CONFIGS="$OUT_CONFIG" "$ARCH_ENV=1" "$PY" tools/gclient_hook.py
  )
  cat "$OUT/args.gn"
  grep -q 'proprietary_codecs *= *true' "$OUT/args.gn" || fail "args.gn missing proprietary_codecs = true"
  grep -q 'ffmpeg_branding *= *"Chrome"' "$OUT/args.gn" || fail "args.gn missing ffmpeg_branding = \"Chrome\""
  check_configured_codecs

  if [[ "$reused_objects" == true ]]; then
    "$PY" "$ROOT/scripts/source-times.py" apply "$SRC" "$OBJECTS_DIR/sources.gz"
    rm -rf "$OBJECTS_DIR"
  fi

  prune_unused_test_trees
  report_ninja_plan
  echo "Disk after fetch & gn gen: $(disk_status)"
}

build() {
  export DEPOT_TOOLS_UPDATE=0
  local stop budget stopped="${RUNNER_TEMP:-/tmp}/ninja-stopped" ninja_pid watchdog rc=0
  stop=$(( ${JOB_START:?JOB_START is required} + ${BUILD_UNTIL_MINUTE:-300} * 60 ))
  budget=$(( stop - $(date +%s) ))
  rm -f "$stopped"
  if (( budget < 600 )); then
    echo "Less than 10 minutes left in slice budget; deferring to next job slice."
    emit_output status=running
    return
  fi
  echo "Running Ninja for up to $(( budget / 60 )) minutes. Disk: $(disk_status)"

  NINJA_STATUS="[%p %f/%t %e] " "$NINJA" -C "$OUT" -j "$(platform_cpus)" "${BUILD_TARGETS[@]}" &
  ninja_pid=$!
  (
    sleep "$budget"
    kill -0 "$ninja_pid" || exit 0
    touch "$stopped"
    kill -TERM "$ninja_pid"
    platform_stop_build
    sleep 600
    kill -KILL "$ninja_pid"
  ) 2> /dev/null &
  watchdog=$!
  wait "$ninja_pid" || rc=$?
  kill "$watchdog" 2> /dev/null || true
  wait "$watchdog" 2> /dev/null || true

  echo "Disk after Ninja slice: $(disk_status)"
  if [[ -f "$stopped" ]]; then
    emit_output status=running
  elif (( rc == 0 )); then
    emit_output status=finished
  else
    fail "Ninja exited with failure code $rc."
  fi
}

distrib() {
  export DEPOT_TOOLS_UPDATE=0
  local out="$WORK/distrib"
  rm -rf "$out" "$DIST_DIR"
  mkdir -p "$out" "$DIST_DIR"
  (
    cd "$SRC/cef/tools" &&
    CEF_ARCHIVE_FORMAT=tar.bz2 "$PY" make_distrib.py \
      --output-dir="$out" \
      --ninja-build \
      "$ARCH_FLAG" \
      --minimal \
      --no-symbols \
      --no-docs
  )
  [[ -f "$out/$DIST_NAME.tar.bz2" ]] || fail "Expected $DIST_NAME.tar.bz2, found: $(ls "$out")"
  mv "$out/$DIST_NAME.tar.bz2" "$DIST_DIR/"
  cp "$OUT/args.gn" "$DIST_DIR/$DIST_NAME.args.gn"
  (cd "$DIST_DIR" && sha256 "$DIST_NAME.tar.bz2" > "$DIST_NAME.tar.bz2.sha256")
  cat "$DIST_DIR/$DIST_NAME.tar.bz2.sha256"
  ls -lh "$DIST_DIR"
}

save() {
  rm -rf "$STATE_DIR"
  mkdir -p "$STATE_DIR"
  pack_chunked "$STATE_DIR" cef "$(dirname "$WORK")" "$(basename "$WORK")"
  (cd "$STATE_DIR" && sha256 cef.tar.zst.part-* > SHA256SUMS)
  du -sh "$STATE_DIR"
}

restore() {
  unpack_chunked "$STATE_DIR" cef "$(dirname "$WORK")" || fail "Failed to restore workspace state."
  [[ -d "$OUT" ]] || fail "Restored workspace is missing $OUT."
  platform_after_checkout
  echo "Disk after restore: $(disk_status)"
}

save_objects() {
  emit_output "name=$OBJECTS_NAME"
  rm -rf "$OBJECTS_DIR"
  mkdir -p "$OBJECTS_DIR"
  toolchain_key > "$OBJECTS_DIR/toolchain.txt"
  echo "$WORK" > "$OBJECTS_DIR/work.txt"
  "$PY" "$ROOT/scripts/source-times.py" record "$SRC" "$OBJECTS_DIR/sources.gz"
  pack_chunked "$OBJECTS_DIR" objects "$SRC/out" "$OUT_CONFIG"
  (cd "$OBJECTS_DIR" && sha256 toolchain.txt work.txt sources.gz objects.tar.zst.part-* > SHA256SUMS)
  du -sh "$OBJECTS_DIR"
  emit_output saved=true
}

find_objects() {
  local run
  emit_output "name=$OBJECTS_NAME"
  run="$(gh api "repos/$GITHUB_REPOSITORY/actions/artifacts?name=$OBJECTS_NAME&per_page=100" \
    --jq '[.artifacts[] | select(.expired | not)] | sort_by(.created_at) | last | .workflow_run.id // empty')"
  if [[ -n "$run" ]]; then
    echo "Found cached object snapshot $OBJECTS_NAME from run $run."
  else
    echo "No prior object snapshot $OBJECTS_NAME found."
  fi
  emit_output "run=$run"
}

drop_objects() {
  local id
  gh api --paginate "repos/$GITHUB_REPOSITORY/actions/artifacts?name=$OBJECTS_NAME&per_page=100" \
    --jq ".artifacts[] | select(.workflow_run.id != ${GITHUB_RUN_ID:?}) | .id" |
    while read -r id; do
      [[ -n "$id" ]] || continue
      gh api -X DELETE "repos/$GITHUB_REPOSITORY/actions/artifacts/$id"
      echo "Deleted superseded object artifact $id"
    done
}

drop_artifacts() {
  local prefix="${1:?usage: cef-build.sh drop-artifacts <prefix>}" id
  gh api --paginate "repos/$GITHUB_REPOSITORY/actions/runs/${SOURCE_RUN_ID:-$GITHUB_RUN_ID}/artifacts" \
    --jq ".artifacts[] | select(.name | startswith(\"$prefix\")) | .id" |
    while read -r id; do
      [[ -n "$id" ]] || continue
      gh api -X DELETE "repos/$GITHUB_REPOSITORY/actions/artifacts/$id"
      echo "Deleted intermediate artifact $id"
    done
}

tag_version() {
  local repo="$GITHUB_SERVER_URL/$GITHUB_REPOSITORY"
  if [[ -n "$(git ls-remote "$repo" "refs/tags/$CEF_VERSION")" ]]; then
    echo "Git tag $CEF_VERSION already exists."
  elif gh api -X POST "repos/$GITHUB_REPOSITORY/git/refs" -f ref="refs/tags/$CEF_VERSION" -f sha="$GITHUB_SHA" > /dev/null; then
    echo "Created Git tag $CEF_VERSION -> $GITHUB_SHA"
  else
    echo "::warning::Could not pre-create tag $CEF_VERSION via GITHUB_TOKEN; release step will target commit SHA."
  fi
}

publish() {
  local files=() file version="" name parsed notes target assets missing attempt
  while IFS= read -r file; do
    files+=("$file")
  done < <(find "$DIST_DIR" -type f -name 'cef_binary_*_minimal.*' | sort)
  (( ${#files[@]} > 0 )) || fail "No distribution files found in $DIST_DIR."

  for file in "${files[@]}"; do
    name="$(basename "$file")"
    parsed="${name#cef_binary_}"
    parsed="${parsed%%_*}"
    [[ -z "$version" || "$parsed" == "$version" ]] ||
      fail "Mixed CEF versions in $DIST_DIR: $version vs $parsed."
    version="$parsed"
    if [[ "$name" == *.sha256 ]]; then
      (cd "$(dirname "$file")" && sha256 -c "$name")
    fi
  done

  notes="First-party Vetra minimal CEF **$version** distributions compiled from official \`chromiumembedded/cef\` and Google Chromium sources with \`proprietary_codecs=true\` and \`ffmpeg_branding=\"Chrome\"\` (H.264, AAC, HEVC).

### Verification

Each \`.tar.bz2\` archive includes a matching \`.tar.bz2.sha256\` checksum, its exact \`args.gn\` build configuration, and a cryptographic **GitHub SLSA Build Provenance** attestation:

\`\`\`bash
gh attestation verify cef_binary_${version}_<platform>_minimal.tar.bz2 --repo $GITHUB_REPOSITORY
\`\`\`

Built on isolated GitHub-hosted runners in $GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/${SOURCE_RUN_ID:-$GITHUB_RUN_ID}."

  if gh release view "$version" > /dev/null 2>&1; then
    gh release upload "$version" "${files[@]}" --clobber
  elif [[ -n "$(git ls-remote "$GITHUB_SERVER_URL/$GITHUB_REPOSITORY" "refs/tags/$version")" ]]; then
    gh release create "$version" "${files[@]}" \
      --verify-tag \
      --title "CEF $version (H.264 / AAC / HEVC)" \
      --notes "$notes"
  else
    target="$(gh api "repos/$GITHUB_REPOSITORY/actions/runs/${SOURCE_RUN_ID:-$GITHUB_RUN_ID}" --jq .head_sha)"
    gh release create "$version" "${files[@]}" \
      --target "$target" \
      --title "CEF $version (H.264 / AAC / HEVC)" \
      --notes "$notes"
  fi

  for attempt in 1 2 3 4 5; do
    assets="$(gh release view "$version" --json assets --jq '.assets[].name')"
    missing=""
    for file in "${files[@]}"; do
      grep -qxF "$(basename "$file")" <<< "$assets" || {
        missing="$(basename "$file")"
        break
      }
    done
    [[ -n "$missing" ]] || break
    (( attempt < 5 )) || fail "Uploaded asset '$missing' did not appear on release $version."
    echo "Waiting for GitHub Releases index to show $missing (retry $attempt)..."
    sleep $(( attempt * 5 ))
  done
  echo "Successfully published assets to release $version"
}

run_stage() {
  local log="${RUNNER_TEMP:-/tmp}/cef-stage.log" rc
  : > "$log"
  set +e
  ( set -e; "$@" ) > >(tee -a "$log") 2>&1
  rc=$?
  set -e
  sleep 1
  if (( rc != 0 )); then
    if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
      {
        echo "### Stage \`$1\` failed (exit $rc)"
        echo '```'
        tail -n 160 "$log"
        echo '```'
      } >> "$GITHUB_STEP_SUMMARY"
    fi
  fi
  return "$rc"
}

stage="${1:-}"
case "$stage" in
  print-config | prepare | find-objects | fetch | restore | build | check-codecs | distrib | save | save-objects | drop-objects)
    load_version
    load_platform
    run_stage "$(echo "$stage" | tr - _)"
    ;;
  tag)
    load_version
    run_stage tag_version
    ;;
  publish)
    run_stage publish
    ;;
  drop-artifacts)
    drop_artifacts "${2:-}"
    ;;
  *)
    echo "usage: $0 <print-config|prepare|find-objects|fetch|restore|build|check-codecs|distrib|save|save-objects|drop-objects|tag|publish|drop-artifacts>" >&2
    exit 2
    ;;
esac
