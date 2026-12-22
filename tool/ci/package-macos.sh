#!/bin/bash
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
app=${1:-"$root/build/macos/Build/Products/Release/kirakara_app.app"}
work="$root/build/dmg"
source "$root/tool/macos_version.sh"
version=${display_version//[!A-Za-z0-9._+-]/-}
output="$root/build/releases/Kirakara-$version-macos-arm64.dmg"

codesign --verify --deep --strict "$app"
mkdir -p "$work" "$(dirname "$output")"
python3 -m venv "$work/venv"
"$work/venv/bin/python" -m pip install --disable-pip-version-check 'dmgbuild==1.6.5'
xcrun swift "$root/tool/ci/dmg-background.swift" "$root/assets/branding/wordmark.png" "$work/background.tiff"
"$work/venv/bin/dmgbuild" -s "$root/tool/ci/dmg-settings.py" \
  -D "app=$app" -D "background=$work/background.tiff" Kirakara "$output"
hdiutil verify "$output"
mount=$(mktemp -d)
trap 'rmdir "$mount"' EXIT
hdiutil attach -readonly -nobrowse -mountpoint "$mount" "$output"
trap 'hdiutil detach "$mount" && rmdir "$mount"' EXIT
codesign --verify --deep --strict "$mount/Kirakara.app"
[[ $(readlink "$mount/Applications") == /Applications ]]
echo "Created $output"
