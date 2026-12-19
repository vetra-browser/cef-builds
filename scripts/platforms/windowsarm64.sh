# Windows ARM64 cross-compiled official Release target (GitHub-hosted windows-2025).
ARCH_FLAG=--arm64-build
OUT_CONFIG=Release_GN_arm64
ARCH_ENV=CEF_ENABLE_ARM64
WINDOWS_CPU=arm64
BUILD_TARGETS=(cefsimple bootstrap bootstrapc)
CEF_PGO=false
platform_gn_defines() { echo "use_thin_lto=false"; }

source "$(dirname "${BASH_SOURCE[0]}")/../lib/windows.sh"
