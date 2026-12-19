# Windows runner preparation & toolchain helpers (GitHub-hosted windows-2025, Git Bash).

WORK="${CEF_WORK:-/c/cef}"
PY=python
export DEPOT_TOOLS_WIN_TOOLCHAIN=0

platform_prepare() {
  free_disk_windows
  select_work_drive_windows
  git config --global core.longpaths true
  if ! command -v zstd > /dev/null; then
    choco install zstandard -y --no-progress
  fi
  ensure_visual_studio
}

platform_after_checkout() {
  ensure_windows_sdk
}

platform_stop_build() {
  local proc
  taskkill //F //T //IM ninja.exe > /dev/null 2>&1 || true
  for proc in clang-cl.exe lld-link.exe mspdbsrv.exe vctip.exe; do
    taskkill //F //IM "$proc" > /dev/null 2>&1 || true
  done
}

platform_cpus() {
  echo "${NUMBER_OF_PROCESSORS:-4}"
}

platform_toolchain_key() {
  local vs msvc
  vs="$("/c/Program Files (x86)/Microsoft Visual Studio/Installer/vswhere.exe" -latest -products '*' -property installationPath | tr -d '\r')"
  for msvc in "$(cygpath -u "$vs")"/VC/Tools/MSVC/*; do
    echo "msvc $(basename "$msvc")"
  done
  grep -E '^SDK_VERSION *=' "$SRC/build/vs_toolchain.py" || true
}

platform_restore_failed() {
  local err_file="$1" dest_dir="$2" line link target
  local pattern="^tar: (.+): Cannot create symlink to '(.+)': No such file or directory$"
  if grep -Ev "Cannot create symlink to|Exiting with failure status" "$err_file" | grep -q .; then
    return 1
  fi
  while IFS= read -r line; do
    [[ $line =~ $pattern ]] || continue
    link="$dest_dir/${BASH_REMATCH[1]}"
    target="${BASH_REMATCH[2]}"
    rm -rf "$link"
    (
      cd "$(dirname "$link")" || exit 0
      if MSYS=winsymlinks:nativestrict ln -s "$target" "$(basename "$link")" 2> /dev/null; then
        exit 0
      fi
      if [[ -e "$target" ]]; then
        cp -r "$target" "$(basename "$link")"
      fi
    )
  done < "$err_file"
}

free_disk_windows() {
  local tool
  df -h /c /d 2> /dev/null || true
  rm -rf /c/Android "/c/Program Files (x86)/Android" /c/ghcup /c/Strawberry /c/rtools* \
    "/c/Program Files/dotnet" "/c/Program Files/MongoDB" "/c/Program Files/PostgreSQL" \
    /c/msys64 /c/Miniconda /c/tools/php* 2> /dev/null || true
  for tool in "${RUNNER_TOOL_CACHE:-/c/hostedtoolcache/windows}"/*; do
    if [[ "$(basename "$tool")" != Python ]]; then
      rm -rf "$tool" 2> /dev/null || true
    fi
  done
}

select_work_drive_windows() {
  local drive=c letter
  if [[ -d /d ]] && (( $(df -k /d | awk 'NR == 2 { print $4 }') > $(df -k /c | awk 'NR == 2 { print $4 }') )); then
    drive=d
  fi
  letter="$(echo "$drive" | tr '[:lower:]' '[:upper:]')"
  WORK="/$drive/cef"
  mkdir -p "/$drive/tmp" "/$drive/vpython"
  df -h /c /d 2> /dev/null || true
  echo "Selected workspace: $WORK"
  if [[ -n "${GITHUB_ENV:-}" ]]; then
    {
      echo "CEF_WORK=$WORK"
      printf 'TEMP=%s:\\tmp\n' "$letter"
      printf 'TMP=%s:\\tmp\n' "$letter"
      printf 'VPYTHON_VIRTUALENV_ROOT=%s:\\vpython\n' "$letter"
    } >> "$GITHUB_ENV"
  fi
}

has_vs_libraries() {
  local vs_path="$1" cpu="$2" msvc
  for msvc in "$(cygpath -u "$vs_path")"/VC/Tools/MSVC/*; do
    if [[ -d "$msvc/lib/$cpu" && -d "$msvc/atlmfc/lib/$cpu" ]]; then
      return 0
    fi
  done
  return 1
}

ensure_visual_studio() {
  local installer="/c/Program Files (x86)/Microsoft Visual Studio/Installer" vs cpu="$WINDOWS_CPU" component major year
  vs="$("$installer/vswhere.exe" -latest -products '*' -property installationPath | tr -d '\r')"
  [[ -n "$vs" ]] || fail "vswhere found no Visual Studio installation."
  major="$("$installer/vswhere.exe" -latest -products '*' -property installationVersion | tr -d '\r' | cut -d. -f1)"
  case "$major" in
    17) year=2022 ;;
    18) year=2026 ;;
    *) fail "Unsupported Visual Studio major version $major at $vs (expected 17/2022 or 18/2026)." ;;
  esac
  echo "Visual Studio $year at $vs"
  if [[ -n "${GITHUB_ENV:-}" ]]; then
    printf 'GYP_MSVS_VERSION=%s\nvs%s_install=%s\n' "$year" "$year" "$vs" >> "$GITHUB_ENV"
  fi
  if has_vs_libraries "$vs" "$cpu"; then
    echo "MSVC/ATL libraries for $cpu: present"
    return
  fi
  [[ "$cpu" == arm64 ]] || fail "Missing $cpu MSVC/ATL libraries in $vs."
  echo "Installing Visual Studio ARM64 C++ / ATL libraries..."
  for component in Microsoft.VisualStudio.Component.VC.Tools.ARM64 Microsoft.VisualStudio.Component.VC.ATL.ARM64; do
    "$installer/setup.exe" modify --installPath "$vs" --add "$component" --quiet --norestart --nocache ||
      fail "Failed to install Visual Studio component $component."
  done
  has_vs_libraries "$vs" "$cpu" || fail "Visual Studio ARM64 libraries still missing after setup."
}

ensure_windows_sdk() {
  local kits="/c/Program Files (x86)/Windows Kits/10" version url
  version="$(sed -n "s/^SDK_VERSION = '\(.*\)'/\1/p" "$SRC/build/vs_toolchain.py" | tr -d '\r')"
  [[ -n "$version" ]] || fail "Could not read SDK_VERSION from $SRC/build/vs_toolchain.py."
  if [[ -d "$kits/Lib/$version/um/$WINDOWS_CPU" && -f "$kits/Debuggers/$WINDOWS_CPU/dbghelp.dll" ]]; then
    echo "Windows SDK $version + Debugging Tools ($WINDOWS_CPU): present"
    return
  fi
  # Official Microsoft Windows SDK installers (https://learn.microsoft.com/windows/apps/windows-sdk/downloads)
  case "$version" in
    10.0.28000.0) url="https://go.microsoft.com/fwlink/?linkid=2382519" ;;
    10.0.26100.0) url="https://go.microsoft.com/fwlink/?linkid=2382321" ;;
    *) fail "Unsupported Windows SDK $version requested by Chromium; add official Microsoft fwlink in scripts/lib/windows.sh." ;;
  esac
  echo "Installing Windows SDK $version from official Microsoft installer ($url)..."
  curl -fsSL -o "$RUNNER_TEMP/winsdksetup.exe" "$url"
  "$RUNNER_TEMP/winsdksetup.exe" //features + //quiet //norestart //ceip off
  [[ -d "$kits/Lib/$version/um/$WINDOWS_CPU" ]] || fail "Windows SDK $version libraries ($WINDOWS_CPU) missing after install."
  [[ -f "$kits/Debuggers/$WINDOWS_CPU/dbghelp.dll" ]] || fail "Windows Debugging Tools dbghelp.dll ($WINDOWS_CPU) missing after install."
}
