#!/bin/sh
# Kudos original code (clean-room). Uses PDFium's public API; contains no MuPDF code.
#
# Downloads the pinned PDFium builds (bblanchon/pdfium-binaries, chromium/8206 = PDFium 161.0.8206.0), checks each
# sha256, and assembles Vendor/PDFium.xcframework (gitignored, never committed) with three dynamic framework slices:
#   ios-arm64                         device
#   ios-arm64_x86_64-simulator        simulator, both architectures in one binary
#   macos-arm64_x86_64                macOS
# Each framework carries PDFium's public headers and its licence files (LICENSE = PDFium's licenses/pdfium.txt,
# LICENSE.pdfium-binaries, licenses/). The headers are also
# copied to Vendor/PDFium/include for the app's header search path, and the licences to Vendor/PDFium/licenses.
#
# Replaces Scripts/build-mupdf.sh. Runs on macOS (uses xcodebuild when present); on Linux it assembles the same
# layout by hand with llvm-lipo / llvm-install-name-tool, which is how it was tested.
#
# usage: Scripts/fetch-pdfium.sh [--force]
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TAG="chromium/8206"
VERSION="161.0.8206"
BASE_URL="https://github.com/bblanchon/pdfium-binaries/releases/download/chromium%2F8206"
VENDOR="$ROOT/Vendor"
OUT="$VENDOR/PDFium.xcframework"
STAMP="$VENDOR/PDFium/VERSION"
# PDFIUM_WORK_DIR, when set, is only the parent folder: the script works in a new folder it makes inside it and
# removes only that folder, never the parent or anything else in it.
WORK_PARENT="${PDFIUM_WORK_DIR:-$ROOT/build-pdfium}"

# package name, sha256
PACKAGES="pdfium-ios-device-arm64.tgz ad59aa2301ce0d893b12007cbdb879b44f188d15ffeed147f6175cd2439b1819
pdfium-ios-simulator-arm64.tgz 06c0c330f1d430d9d71a8cc8e471af86306f74415e1a052f6255198c1f2298b5
pdfium-ios-simulator-x64.tgz fc69914ce778d5cfa82d83068de44edea5c25f1f071ba520e415ed206192ccf8
pdfium-mac-univ.tgz e10ba3e47c70dbd9d16f087d132568d543d3bc8bf243136e66aa853323318bbf"

if [ "${1:-}" != "--force" ] && [ -d "$OUT" ] && [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$TAG" ]; then
    echo "fetch-pdfium: Vendor/PDFium.xcframework is already $TAG (pass --force to rebuild)"
    exit 0
fi

pick() {
    for tool in "$@"; do
        if command -v "$tool" >/dev/null 2>&1; then
            echo "$tool"
            return 0
        fi
    done
    echo "fetch-pdfium: none of [$*] is installed" >&2
    exit 1
}
LIPO="${LIPO:-$(pick lipo llvm-lipo llvm-lipo-18)}"
INSTALL_NAME_TOOL="${INSTALL_NAME_TOOL:-$(pick install_name_tool llvm-install-name-tool llvm-install-name-tool-18)}"

sha256_of() {
    if command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | cut -d' ' -f1
    else
        sha256sum "$1" | cut -d' ' -f1
    fi
}

mkdir -p "$WORK_PARENT"
WORK="$(mktemp -d "$WORK_PARENT/fetch-pdfium.XXXXXX")"
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
mkdir -p "$WORK/download" "$WORK/extract" "$WORK/frameworks"

echo "$PACKAGES" | while read -r name expected; do
    echo "fetch-pdfium: downloading $name"
    curl -fsSL --retry 3 -o "$WORK/download/$name" "$BASE_URL/$name"
    actual="$(sha256_of "$WORK/download/$name")"
    if [ "$actual" != "$expected" ]; then
        echo "fetch-pdfium: checksum mismatch for $name" >&2
        echo "  expected $expected" >&2
        echo "  got      $actual" >&2
        exit 1
    fi
    dir="$WORK/extract/${name%.tgz}"
    mkdir -p "$dir"
    tar -xzf "$WORK/download/$name" -C "$dir"
done

DEVICE="$WORK/extract/pdfium-ios-device-arm64"
SIM_ARM="$WORK/extract/pdfium-ios-simulator-arm64"
SIM_X64="$WORK/extract/pdfium-ios-simulator-x64"
MAC="$WORK/extract/pdfium-mac-univ"

copy_headers() {  # source package, destination Headers directory
    mkdir -p "$2"
    for header in "$1"/include/*.h; do
        cp "$header" "$2/"
    done
    if [ -d "$1/include/cpp" ]; then
        cp -R "$1/include/cpp" "$2/"
    fi
}

copy_licences() {  # source package, destination directory
    # The package's top-level LICENSE is pdfium-binaries' MIT licence for its build scripts, not PDFium's.
    # PDFium's own licence (BSD-3-Clause and Apache-2.0) is licenses/pdfium.txt: ship that as LICENSE, and keep
    # the MIT text under its own name.
    mkdir -p "$2/licenses"
    cp "$1/licenses/pdfium.txt" "$2/LICENSE"
    cp "$1/LICENSE" "$2/LICENSE.pdfium-binaries"
    cp "$1"/licenses/* "$2/licenses/"
}

# iOS device: the package's framework as built (install name @rpath/pdfium.framework/pdfium), plus headers and
# licences. iOS frameworks are flat bundles.
DEV_FW="$WORK/frameworks/ios-arm64/pdfium.framework"
mkdir -p "$(dirname "$DEV_FW")"
cp -R "$DEVICE/lib/pdfium.framework" "$DEV_FW"
copy_headers "$DEVICE" "$DEV_FW/Headers"
copy_licences "$DEVICE" "$DEV_FW"

# iOS simulator: one binary with both architectures.
SIM_FW="$WORK/frameworks/ios-arm64_x86_64-simulator/pdfium.framework"
mkdir -p "$(dirname "$SIM_FW")"
cp -R "$SIM_ARM/lib/pdfium.framework" "$SIM_FW"
rm -f "$SIM_FW/pdfium"
"$LIPO" -create "$SIM_ARM/lib/pdfium.framework/pdfium" "$SIM_X64/lib/pdfium.framework/pdfium" -output "$SIM_FW/pdfium"
copy_headers "$SIM_ARM" "$SIM_FW/Headers"
copy_licences "$SIM_ARM" "$SIM_FW"

# macOS: the package ships only a universal dylib, so wrap it in a versioned framework.
MAC_FW="$WORK/frameworks/macos-arm64_x86_64/pdfium.framework"
mkdir -p "$MAC_FW/Versions/A/Resources"
cp "$MAC/lib/libpdfium.dylib" "$MAC_FW/Versions/A/pdfium"
"$INSTALL_NAME_TOOL" -id "@rpath/pdfium.framework/Versions/A/pdfium" "$MAC_FW/Versions/A/pdfium"
copy_headers "$MAC" "$MAC_FW/Versions/A/Headers"
copy_licences "$MAC" "$MAC_FW/Versions/A/Resources"
cat > "$MAC_FW/Versions/A/Resources/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>pdfium</string>
  <key>CFBundleIdentifier</key>
  <string>io.github.bblanchon.pdfium</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>pdfium</string>
  <key>CFBundlePackageType</key>
  <string>FMWK</string>
  <key>CFBundleShortVersionString</key>
  <string>$VERSION</string>
  <key>CFBundleVersion</key>
  <string>$VERSION</string>
  <key>CFBundleSupportedPlatforms</key>
  <array>
    <string>MacOSX</string>
  </array>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
</dict>
</plist>
PLIST
ln -s A "$MAC_FW/Versions/Current"
ln -s Versions/Current/pdfium "$MAC_FW/pdfium"
ln -s Versions/Current/Headers "$MAC_FW/Headers"
ln -s Versions/Current/Resources "$MAC_FW/Resources"
# install_name_tool invalidates the signature; re-sign ad hoc where codesign exists (Xcode re-signs on embed).
if command -v codesign >/dev/null 2>&1; then
    codesign --force --sign - "$MAC_FW/Versions/A/pdfium"
fi

rm -rf "$OUT"
mkdir -p "$VENDOR"
if command -v xcodebuild >/dev/null 2>&1; then
    xcodebuild -create-xcframework \
        -framework "$DEV_FW" \
        -framework "$SIM_FW" \
        -framework "$MAC_FW" \
        -output "$OUT"
else
    # Same layout xcodebuild writes, for machines without Xcode.
    mkdir -p "$OUT"
    cp -R "$WORK/frameworks/ios-arm64" "$WORK/frameworks/ios-arm64_x86_64-simulator" \
        "$WORK/frameworks/macos-arm64_x86_64" "$OUT/"
    cat > "$OUT/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>AvailableLibraries</key>
  <array>
    <dict>
      <key>LibraryIdentifier</key>
      <string>ios-arm64</string>
      <key>LibraryPath</key>
      <string>pdfium.framework</string>
      <key>SupportedArchitectures</key>
      <array><string>arm64</string></array>
      <key>SupportedPlatform</key>
      <string>ios</string>
    </dict>
    <dict>
      <key>LibraryIdentifier</key>
      <string>ios-arm64_x86_64-simulator</string>
      <key>LibraryPath</key>
      <string>pdfium.framework</string>
      <key>SupportedArchitectures</key>
      <array><string>arm64</string><string>x86_64</string></array>
      <key>SupportedPlatform</key>
      <string>ios</string>
      <key>SupportedPlatformVariant</key>
      <string>simulator</string>
    </dict>
    <dict>
      <key>LibraryIdentifier</key>
      <string>macos-arm64_x86_64</string>
      <key>LibraryPath</key>
      <string>pdfium.framework</string>
      <key>SupportedArchitectures</key>
      <array><string>arm64</string><string>x86_64</string></array>
      <key>SupportedPlatform</key>
      <string>macos</string>
    </dict>
  </array>
  <key>CFBundlePackageType</key>
  <string>XFWK</string>
  <key>XCFrameworkFormatVersion</key>
  <string>1.0</string>
</dict>
</plist>
PLIST
fi

rm -rf "$VENDOR/PDFium"
copy_headers "$DEVICE" "$VENDOR/PDFium/include"
copy_licences "$DEVICE" "$VENDOR/PDFium"
echo "$TAG" > "$STAMP"
echo "fetch-pdfium: built Vendor/PDFium.xcframework ($TAG, PDFium $VERSION)"
