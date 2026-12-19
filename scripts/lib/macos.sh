# macOS runner preparation & Xcode selection helpers (GitHub-hosted xcode-27 Apple Silicon).

WORK="$HOME/cef"
XCODE_VERSION="${XCODE_VERSION:-27.0}"
XCODE_APP=/Applications/Xcode-cef.app

platform_toolchain_key() {
  xcodebuild -version | tr '\n' ' '
  echo "sdk $(xcrun --sdk macosx --show-sdk-version)"
}

platform_prepare() {
  sudo mdutil -a -i off > /dev/null 2>&1 || true
  select_xcode_macos
  free_disk_macos
  if ! command -v gtar > /dev/null || ! command -v zstd > /dev/null; then
    brew install gnu-tar zstd
  fi
}

select_xcode_macos() {
  local want="/Applications/Xcode_${XCODE_VERSION}.app" keep app
  if [[ ! -d "$want" ]]; then
    want="$(dirname "$(dirname "$(xcode-select -p)")")"
    echo "::warning::Xcode $XCODE_VERSION not found on image; falling back to $want."
  fi
  keep="$(cd "$want" && pwd -P)"
  for app in /Applications/Xcode*.app; do
    if [[ -L "$app" ]]; then
      sudo rm -f "$app"
    elif [[ "$app" != "$keep" ]]; then
      echo "Removing unused Xcode bundle: $app"
      sudo rm -rf "$app"
    fi
  done
  if [[ "$keep" != "$XCODE_APP" ]]; then
    sudo mv "$keep" "$XCODE_APP"
  fi
  sudo xcode-select --switch "$XCODE_APP"
  xcodebuild -version
  xcrun --sdk macosx --show-sdk-path
}

free_disk_macos() {
  local tool
  xcrun simctl delete all > /dev/null 2>&1 || true
  sudo xcrun simctl runtime delete all > /dev/null 2>&1 || true
  sudo rm -rf "${ANDROID_HOME:-$HOME/Library/Android/sdk}" "$HOME/.dotnet"
  for tool in "${RUNNER_TOOL_CACHE:-$HOME/hostedtoolcache}"/*; do
    if [[ "$(basename "$tool")" != Python ]]; then
      sudo rm -rf "$tool"
    fi
  done
}
