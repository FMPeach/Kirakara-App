set -eu
show_root="${KIRAKARA_SHOW_ROOT:-$SRCROOT/../../Kirakara-Show}"
framework="$show_root/build/$PLATFORM_NAME/KirakaraShow.framework"
if [ ! -f "$framework/KirakaraShow" ]; then
  echo "error: Run bash tools/build-ios.sh $PLATFORM_NAME in Kirakara-Show and set KIRAKARA_SHOW_ROOT to its root." >&2
  exit 1
fi
destination="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH/KirakaraShow.framework"
ditto "$framework" "$destination"
if [ "${CODE_SIGNING_ALLOWED:-YES}" = YES ]; then
  codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" --timestamp=none "$destination"
fi
resources="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
ditto "$SRCROOT/../assets/fonts" "$resources/fonts"
cp "$SRCROOT/../assets/branding/idle-background.png" "$resources/idle-background.png"
