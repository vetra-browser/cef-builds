# Linux ARM64 cross-compiled official Release target (GitHub-hosted ubuntu-24.04, Debian arm64 sysroot).
ARCH_FLAG=--arm64-build
OUT_CONFIG=Release_GN_arm64
ARCH_ENV=CEF_ENABLE_ARM64
CEF_INSTALL_SYSROOT=amd64,arm64
CEF_PGO=false
LINUX_GN_DEFINES="use_thin_lto=false"

source "$(dirname "${BASH_SOURCE[0]}")/../lib/linux.sh"
