#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")"
fail() { echo "flutterw: $*" >&2; exit 1; }
case "$(uname -s):$(uname -m)" in
  Darwin:arm64)
    sdk="$PWD/.kfe/flutter-macos"
    lock() { /usr/bin/plutil -extract "flutter.$1" raw -o - engine/engine.lock.json; }
    source tool/macos_version.sh
    export FLUTTER_XCODE_KIRAKARA_DISPLAY_VERSION="$display_version"
    ;;
  Linux:x86_64)
    sdk="$PWD/.kfe/flutter-linux"
    lock() { jq -er --arg key "$1" '.flutter[$key]' engine/engine.lock.json; }
    ;;
  *) fail "Use an Apple Silicon Mac or an x86_64 Linux Android builder." ;;
esac
version=$(lock version)
revision=$(lock frameworkRevision)
engine=$(lock engineRevision)
repository=$(lock repository)
flutter="$sdk/bin/flutter"

for arg in "$@"; do
  case "$arg" in
    --local-engine*) fail "This wrapper uses the official Flutter engine." ;;
  esac
done
unset FLUTTER_ENGINE FLUTTER_PREBUILT_ENGINE_VERSION LOCAL_ENGINE LOCAL_ENGINE_HOST LOCAL_ENGINE_SRC_PATH
if [[ ! -e "$sdk" ]]; then
  mkdir -p .kfe
  git clone --depth 1 --branch "$version" --single-branch "$repository" "$sdk"
  git -C "$sdk" checkout --detach "$revision"
fi

[[ -d "$sdk/.git" && -x "$flutter" ]] || fail "Incomplete Flutter checkout: $sdk"
[[ $(git -C "$sdk" config --get remote.origin.url) == "$repository" &&
   $(git -C "$sdk" rev-parse HEAD) == "$revision" &&
   $(git -C "$sdk" rev-parse "refs/tags/$version^{commit}") == "$revision" ]] ||
  fail "Expected Flutter $version ($revision). Move $sdk aside and run again."
[[ $(<"$sdk/bin/internal/engine.version") == "$engine" ]] ||
  fail "Expected engine $engine in $sdk."

export FLUTTER_ROOT="$sdk"
export PATH="$sdk/bin:$PATH"
# Forward the verified file path through Flutter's xcodebuild settings.
if [[ -n ${KIRAKARA_SHOW_HOST_DYLIB:-} ]]; then
  export FLUTTER_XCODE_KIRAKARA_SHOW_HOST_DYLIB="$KIRAKARA_SHOW_HOST_DYLIB"
fi
if [[ -n "${KIRAKARA_SHOW_ROOT:-}" ]]; then
  export FLUTTER_XCODE_KIRAKARA_SHOW_ROOT="$KIRAKARA_SHOW_ROOT"
fi
if [[ ${1:-} == build && ${2:-} == macos ]]; then
  "$flutter" precache --macos
  set -- "$@" --build-name="$build_name" --build-number="$build_number"
fi
exec "$flutter" "$@"
