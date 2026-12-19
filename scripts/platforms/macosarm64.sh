# macOS ARM64 (Apple Silicon) official Release target (GitHub-hosted xcode-27).
ARCH_FLAG=--arm64-build
OUT_CONFIG=Release_GN_arm64
ARCH_ENV=CEF_ENABLE_ARM64

source "$(dirname "${BASH_SOURCE[0]}")/../lib/macos.sh"
