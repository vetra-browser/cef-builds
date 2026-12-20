# Linux runner preparation & sysroot helpers (GitHub-hosted ubuntu-24.04).

export CEF_INSTALL_SYSROOT
export DEBIAN_FRONTEND=noninteractive

BUILD_TARGETS=(cefsimple chrome_sandbox)
WORK="${CEF_WORK:-$HOME/cef}"

platform_gn_defines() {
  echo "use_sysroot=true is_cfi=false is_component_ffmpeg=true${LINUX_GN_DEFINES:+ $LINUX_GN_DEFINES}"
}

platform_prepare() {
  free_disk_linux
  select_work_disk_linux
  if ! command -v zstd > /dev/null; then
    sudo apt-get update -q
    sudo apt-get install -y -q zstd
  fi
}

platform_after_checkout() {
  sudo "$SRC/build/install-build-deps.sh" --no-prompt --no-chromeos-fonts --no-arm --no-nacl
}

free_disk_linux() {
  local tool
  sudo rm -rf /usr/share/dotnet /usr/local/lib/android /usr/local/share/boost \
    /usr/local/share/chromium /usr/local/share/powershell /usr/share/swift \
    /opt/ghc /usr/local/.ghcup /opt/microsoft /opt/google /opt/az \
    /usr/local/julia* /usr/local/lib/node_modules || true
  for tool in "${RUNNER_TOOL_CACHE:-/opt/hostedtoolcache}"/*; do
    if [[ "$(basename "$tool")" != Python ]]; then
      sudo rm -rf "$tool"
    fi
  done
  sudo docker image prune --all --force > /dev/null 2>&1 || true
}

select_work_disk_linux() {
  local root_avail mnt_avail=0
  root_avail="$(df -k --output=avail / | tail -n 1)"
  if mountpoint -q /mnt; then
    mnt_avail="$(df -k --output=avail /mnt | tail -n 1)"
  fi
  if (( mnt_avail > root_avail )); then
    WORK=/mnt/cef
  else
    WORK="$HOME/cef"
  fi
  sudo mkdir -p "$WORK"
  sudo chown "$(id -u):$(id -g)" "$WORK"
  df -h / /mnt 2> /dev/null || true
  echo "Selected workspace: $WORK"
  if [[ -n "${GITHUB_ENV:-}" ]]; then
    echo "CEF_WORK=$WORK" >> "$GITHUB_ENV"
  fi
}
