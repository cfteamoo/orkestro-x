#!/usr/bin/env bash
# Build the RDP helper, linked against FreeRDP 3.x via pkg-config.
# On macOS FreeRDP comes from Homebrew (brew install freerdp); PKG_CONFIG_PATH points at its .pc files.
set -euo pipefail
cd "$(dirname "$0")"

OUT="${1:-build/orkestro-rdp-helper}"
mkdir -p "$(dirname "$OUT")"

PKGS="freerdp-client3 freerdp3 winpr3"
CFLAGS="$(pkg-config --cflags $PKGS)"
LIBS="$(pkg-config --libs $PKGS)"

EXTRA=""
if [ "$(uname)" = "Darwin" ]; then
  EXTRA="-Wl,-rpath,$(brew --prefix)/lib -Wl,-headerpad_max_install_names -mmacosx-version-min=13.0 -framework CoreFoundation"
fi

CC="${CC:-clang}"
$CC -O2 -Wall -Wno-deprecated-declarations $EXTRA -o "$OUT" helper.c clipfiles.c compose.c inbuf.c box.c $CFLAGS $LIBS
echo "built $OUT"
