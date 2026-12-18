#!/bin/bash
# Sourced by flutterw.sh and the package check. Keep the build number in sync with Android.
display_version=$(plutil -extract version raw -o - "$(dirname "${BASH_SOURCE[0]}")/../config/package.json")
version_pattern='^[vV]?([0-9]{1,4})\.([0-9]{1,3})(\.([0-9]{1,3}))?([+[:space:]-]|$)'
if [[ ! $display_version =~ $version_pattern ]]; then
  echo "Invalid version in config/package.json: $display_version" >&2
  return 1
fi
major=$((10#${BASH_REMATCH[1]}))
minor=$((10#${BASH_REMATCH[2]}))
patch=$((10#${BASH_REMATCH[4]:-0}))
build_name="$major.$minor.$patch"
build_number=$((major * 1000000 + minor * 1000 + patch))
