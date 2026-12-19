# macOS x86_64 cross-compiled official Release target (GitHub-hosted xcode-27 Apple Silicon).
ARCH_FLAG=--x64-build
OUT_CONFIG=Release_GN_x64
ARCH_ENV=CEF_ENABLE_AMD64

source "$(dirname "${BASH_SOURCE[0]}")/../lib/macos.sh"
