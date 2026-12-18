set -eu
build_dir="$PROJECT_TEMP_DIR/kirakara-show"
frameworks="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
resources="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
"$FLUTTER_ROOT/bin/cache/dart-sdk/bin/dart" "$SRCROOT/../tool/prepare_show.dart" macos-arm64 "$build_dir"
mkdir -p "$frameworks" "$resources"
install -m 755 "$build_dir/libshow_host.dylib" "$frameworks/"
install -m 644 "$SRCROOT/../assets/branding/idle-background.png" "$resources/"
codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$frameworks/libshow_host.dylib"
