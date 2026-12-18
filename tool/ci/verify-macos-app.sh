#!/bin/bash
set -euo pipefail

fail() { echo "macOS package: $*" >&2; exit 1; }
app=$1
source_dylib=${KIRAKARA_SHOW_HOST_DYLIB:?Missing verified Show library}
plist="$app/Contents/Info.plist"
[[ -f "$plist" ]] || fail "Missing $plist"
source "$(dirname "$0")/../macos_version.sh"
[[ $(plutil -extract CFBundleShortVersionString raw -o - "$plist") == "$build_name" &&
   $(plutil -extract CFBundleVersion raw -o - "$plist") == "$build_number" &&
   $(plutil -extract KirakaraDisplayVersion raw -o - "$plist") == "$display_version" ]] ||
  fail "Expected $display_version ($build_name, build $build_number) in Info.plist"
echo "Verified version: $display_version ($build_name, build $build_number)"
[[ $(plutil -extract LSMinimumSystemVersion raw -o - "$plist") == 13.0 ]] ||
  fail "Expected a macOS 13.0 deployment target"
main="$app/Contents/MacOS/$(plutil -extract CFBundleExecutable raw -o - "$plist")"
host="$app/Contents/Frameworks/libshow_host.dylib"
[[ -x "$main" && -f "$host" && ! -L "$host" ]] || fail "Missing executable or embedded Show library"

for binary in "$main" "$host"; do
  file "$binary"
  [[ $(lipo -archs "$binary") == arm64 ]] || fail "Expected arm64 only: $binary"
  otool -L "$binary" | awk '
    { print }
    NR > 1 && $1 !~ /^(@(rpath|loader_path|executable_path)\/|\/System\/Library\/|\/usr\/lib\/)/ { bad=1 }
    END { exit bad }
  ' || fail "Unexpected linked dependency in $binary"
done

codesign --verify --strict --verbose=2 "$host"
codesign --verify --deep --strict --verbose=2 "$app"

# Removing a signature can leave a different __LINKEDIT size. Reproduce the
# embed step on a second copy with the same filename, then compare every byte.
scratch=$(mktemp -d)
expected="$scratch/libshow_host.dylib"
trap 'rm -f "$expected"; rmdir "$scratch"' EXIT
install -m 755 "$source_dylib" "$expected"
codesign --force --sign - "$expected"
cmp "$expected" "$host" || fail "Bundled Show differs from the verified artifact"
shasum -a 256 "$source_dylib" "$expected" "$host"

# Resolve the same Frameworks path as the Runner, without starting the UI or creating a host.
KIRAKARA_BUNDLE="$app" xcrun swift -e '
  import Foundation
  import Darwin
  let bundle = Bundle(path: ProcessInfo.processInfo.environment["KIRAKARA_BUNDLE"]!)!
  let path = bundle.privateFrameworksURL!.appendingPathComponent("libshow_host.dylib").path
  guard let handle = dlopen(path, RTLD_NOW | RTLD_LOCAL) else {
    fatalError(String(cString: dlerror()))
  }
  for name in ["show_host_create", "show_host_copy_preview"] {
    guard dlsym(handle, name) != nil else { fatalError("Missing Show symbol: \(name)") }
  }
  print("Verified Show: \(path)")
'
