# Linux x86_64 official Release target (GitHub-hosted ubuntu-24.04, Debian amd64 sysroot).
ARCH_FLAG=--x64-build
OUT_CONFIG=Release_GN_x64
ARCH_ENV=CEF_ENABLE_AMD64
CEF_INSTALL_SYSROOT=amd64

source "$(dirname "${BASH_SOURCE[0]}")/../lib/linux.sh"
