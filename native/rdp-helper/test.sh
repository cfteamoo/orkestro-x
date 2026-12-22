#!/usr/bin/env bash
# Native tests for the RDP helper (no RDP server needed): clipboard text, images and files.
set -euo pipefail
cd "$(dirname "$0")"
PKGS="freerdp-client3 freerdp3 winpr3"
mkdir -p build
# compose.c: CoreFoundation puts names together (macOS only).
CF=""
[ "$(uname)" = "Darwin" ] && CF="-framework CoreFoundation"
${CC:-clang} -O1 -g -Wall -Wno-deprecated-declarations -o build/test_clipfiles test_clipfiles.c clipfiles.c compose.c $CF \
  $(pkg-config --cflags --libs $PKGS)
./build/test_clipfiles
${CC:-clang} -O1 -g -Wall -o build/test_inbuf test_inbuf.c inbuf.c
./build/test_inbuf
${CC:-clang} -O1 -g -Wall -Wno-deprecated-declarations -o build/test_clip test_clip.c clipfiles.c compose.c $CF inbuf.c box.c \
  $(pkg-config --cflags --libs $PKGS)
./build/test_clip

# The sandbox (macOS only), with the helper just built: what it must and must not be able to do.
if [ "$(uname)" = "Darwin" ] && [ -x build/orkestro-rdp-helper ]; then
  BOX="$(mktemp -d)"
  INHOME="$HOME/orkestro-sandbox-test-$$.txt"
  trap 'rm -rf "$BOX" "$INHOME"' EXIT
  mkdir -p "$BOX/clipboard" "$BOX/private"
  echo secret > "$BOX/private/key"
  echo staged > "$BOX/clipboard/staged"
  echo mine > "$INHOME"
  ./build/orkestro-rdp-helper --boxtest "$BOX/clipboard" "$BOX/private/key" "$BOX/outside" "$INHOME"
  [ ! -e "$BOX/outside" ]
  echo "sandbox test passed"
fi
