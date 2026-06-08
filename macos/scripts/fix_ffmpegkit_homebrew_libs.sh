#!/bin/bash
set -euo pipefail

APP_PATH="${1:-build/macos/Build/Products/Release/youtube2mp4.app}"
if [[ ! -d "$APP_PATH" ]]; then
  echo "Usage: $0 path/to/YourApp.app"
  echo "Default path: build/macos/Build/Products/Release/youtube2mp4.app"
  exit 1
fi

FRAMEWORKS_DIR="$APP_PATH/Contents/Frameworks"
if [[ ! -d "$FRAMEWORKS_DIR" ]]; then
  echo "Error: Frameworks directory not found in $APP_PATH"
  exit 1
fi

HOMEBREW_PREFIX="/opt/homebrew"

LIBS=(
  "$HOMEBREW_PREFIX/opt/fontconfig/lib/libfontconfig.1.dylib"
  "$HOMEBREW_PREFIX/opt/freetype/lib/libfreetype.6.dylib"
  "$HOMEBREW_PREFIX/opt/zlib/lib/libz.1.dylib"
  "$HOMEBREW_PREFIX/opt/fribidi/lib/libfribidi.0.dylib"
  "$HOMEBREW_PREFIX/opt/harfbuzz/lib/libharfbuzz.0.dylib"
  "$HOMEBREW_PREFIX/opt/glib/lib/libglib-2.0.0.dylib"
  "$HOMEBREW_PREFIX/opt/gettext/lib/libintl.8.dylib"
  "$HOMEBREW_PREFIX/opt/pcre2/lib/libpcre2-8.0.dylib"
  "$HOMEBREW_PREFIX/opt/graphite2/lib/libgraphite2.3.dylib"
  "$HOMEBREW_PREFIX/opt/libiconv/lib/libiconv.2.dylib"
  "$HOMEBREW_PREFIX/opt/libsamplerate/lib/libsamplerate.0.dylib"
  "$HOMEBREW_PREFIX/opt/srt/lib/libsrt.1.5.dylib"
)

copy_and_patch_lib() {
  local libpath="$1"
  local dest="$FRAMEWORKS_DIR/$(basename "$libpath")"
  if [[ ! -f "$libpath" ]]; then
    echo "Missing Homebrew library: $libpath"
    exit 1
  fi
  cp -L "$libpath" "$dest"
  install_name_tool -id "@rpath/$(basename "$libpath")" "$dest"
}

for lib in "${LIBS[@]}"; do
  copy_and_patch_lib "$lib"
done

PATTERN_LIBS=()
for lib in "${LIBS[@]}"; do
  PATTERN_LIBS+=("$(basename "$lib")")
done

find "$FRAMEWORKS_DIR" -type f \( -name '*.dylib' -o -name '*.so' -o -perm +111 \) | while read -r binary; do
  for basename in "${PATTERN_LIBS[@]}"; do
    if otool -L "$binary" | grep -F -q "/opt/homebrew/opt/${basename%%.*}"; then
      echo "Patching $binary -> @rpath/$basename"
      install_name_tool -change "/opt/homebrew/opt/${basename%%.*}/lib/$basename" "@rpath/$basename" "$binary" || true
    fi
  done
  for fullpath in "${LIBS[@]}"; do
    if otool -L "$binary" | grep -F -q "$fullpath"; then
      echo "Patching $binary -> @rpath/$(basename "$fullpath")"
      install_name_tool -change "$fullpath" "@rpath/$(basename "$fullpath")" "$binary"
    fi
  done
done

# Re-sign after binary patching
if command -v codesign >/dev/null 2>&1; then
  echo "Re-signing $APP_PATH"
  codesign --force --deep --sign - "$APP_PATH"
  echo "codesign verify:"
  codesign --verify --deep --strict --verbose=2 "$APP_PATH"
fi

echo "Fix complete. Verify the app by opening it or running spctl/codesign verify."
