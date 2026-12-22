#!/usr/bin/env bash
# Runs the real mac-capture ScreenCaptureKit sources against a stubbed libobs and checks that an excluded
# full-screen magenta app never shows up in captured frames. Needs Screen Recording permission for the terminal.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "${here}/../../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT

simde=$(nix build --no-link --print-out-paths nixpkgs#simde)
sdk=$(xcrun --show-sdk-path)

mkdir -p "${work}/gen" "${work}/MagentaTest.app/Contents/MacOS"
sed -e 's/@\([A-Z_]*\)@/0/g' -e 's|#cmakedefine \(.*\)|/* \1 */|' "${root}/libobs/obsconfig.h.in" > "${work}/gen/obsconfig.h"

cp "${here}/MagentaTest-Info.plist" "${work}/MagentaTest.app/Contents/Info.plist"
swiftc -O "${here}/magenta-app.swift" -o "${work}/MagentaTest.app/Contents/MacOS/MagentaTest"
codesign -s - --force "${work}/MagentaTest.app"

capture="${root}/plugins/mac-capture"
xcrun clang -O1 -g -fno-objc-arc -fblocks -w -isysroot "${sdk}" -mmacosx-version-min=13.0 \
  -I"${root}/libobs" -I"${work}/gen" -I"${simde}/include" -I"${capture}" \
  "${here}/main.m" "${here}/stubs.m" \
  "${capture}/mac-sck-video-capture.m" "${capture}/mac-sck-exclusion.m" "${capture}/mac-sck-common.m" \
  "${capture}/window-utils.m" "${root}/libobs/util/threading-posix.c" \
  -framework AppKit -framework ScreenCaptureKit -framework CoreMedia -framework CoreVideo \
  -framework IOSurface -framework CoreGraphics -Wl,-undefined,dynamic_lookup \
  -o "${work}/sck-exclusion-test"

"${work}/sck-exclusion-test" "${work}/MagentaTest.app" 2> "${work}/test.log"
