set -eu
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
show_root="${KIRAKARA_SHOW_ROOT:-$SRCROOT/../../Kirakara-Show}"
skia_root="${KIRAKARA_SKIA_INCLUDE_DIR:-$show_root/build-deps/skia}"
skia_lib="${KIRAKARA_SKIA_LIBRARY:-$skia_root/out/Release-macos-arm64/libskia.a}"
build_dir="$PROJECT_TEMP_DIR/kirakara-show"
frameworks="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
resources="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
cmake -S "$show_root" -B "$build_dir" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOSX_DEPLOYMENT_TARGET" \
    -DKIRAKARA_BUILD_TESTS=OFF \
    -DKIRAKARA_BUILD_SKIA=ON \
    -DKIRAKARA_BUILD_MACOS_DEMO=OFF \
    -DKIRAKARA_BUILD_MACOS_HOST=ON \
    -DKIRAKARA_SKIA_INCLUDE_DIR="$skia_root" \
    -DKIRAKARA_SKIA_LIBRARY="$skia_lib"
cmake --build "$build_dir" --target kirakara_host --parallel 6
mkdir -p "$frameworks" "$resources"
install -m 755 "$build_dir/libkirakara_host.dylib" "$frameworks/"
install -m 644 "$SRCROOT/../assets/branding/idle-background.png" "$resources/"
codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$frameworks/libkirakara_host.dylib"
