# Windows x86_64 official Release target (GitHub-hosted windows-2025).
ARCH_FLAG=--x64-build
OUT_CONFIG=Release_GN_x64
ARCH_ENV=CEF_ENABLE_AMD64
WINDOWS_CPU=x64
BUILD_TARGETS=(cefclient bootstrap bootstrapc)

source "$(dirname "${BASH_SOURCE[0]}")/../lib/windows.sh"
