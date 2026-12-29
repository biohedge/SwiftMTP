#!/bin/zsh
# Локальная сборка без песочницы, расширения Finder и CLI. Нужны SDK macOS 26, pkg-config и libusb.
set -eu
cd "${0:A:h}"
sdk="${SDKROOT:-/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk}"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
app="$tmp/SwiftMTP Local.app"
out="$app/Contents"
resources="$out/Resources"
mkdir -p "$out"/{MacOS,Frameworks,Resources}
cp lib/*.dylib "$out/Frameworks/"
clang -isysroot "$sdk" -mmacosx-version-min=12.0 -dynamiclib $(pkg-config --cflags libusb-1.0) \
    GomtpShim/DBIUSB.c -Wl,-reexport_library,lib/libusb.dylib \
    -install_name @loader_path/dbiusb.dylib -Wl,-rpath,@loader_path \
    -o "$out/Frameworks/dbiusb.dylib"
install_name_tool -change @loader_path/libusb.dylib @loader_path/dbiusb.dylib "$out/Frameworks/gomtp.dylib"
install -m 755 SwiftMTP/Services/ReleaseMTP.sh "$resources/"
cp Assets.xcassets/*.imageset/*.png "$resources/"
cp MTPIcon.icon/Assets/usb-c-icon-675689-512.png "$resources/MTPIcon.png"
cp Info.plist "$out/"
plist="$out/Info.plist"
plutil -insert CFBundleIconFile -string MTPIcon.png "$plist"
plutil -replace CFBundleIdentifier -string me.neighborz.swiftmtp.local "$plist"
plutil -replace CFBundleDisplayName -string 'SwiftMTP Local' "$plist"
plutil -replace CFBundleName -string 'SwiftMTP Local' "$plist"
plutil -replace CFBundleShortVersionString -string 1.4.0 "$plist"
plutil -replace CFBundleVersion -string 1 "$plist"
# Не перехватываем ссылки и меню служб установленного приложения.
plutil -remove CFBundleURLTypes "$plist"
plutil -remove NSServices "$plist"
plutil -remove NSSupportsLiveActivities "$plist"
python3 - "$resources" <<'PY'
import json, pathlib, plistlib, sys
tables = {}
for key, entry in json.loads(pathlib.Path("Localizable.xcstrings").read_text())["strings"].items():
    for locale, translation in entry.get("localizations", {}).items():
        tables.setdefault(locale, {})[key] = translation["stringUnit"]["value"]
for locale, strings in tables.items():
    folder = pathlib.Path(sys.argv[1]) / (locale + ".lproj")
    folder.mkdir()
    (folder / "Localizable.strings").write_bytes(plistlib.dumps(strings, fmt=plistlib.FMT_BINARY))
PY

# Макросы предпросмотра доступны только в Xcode.
for src in SwiftMTP/**/*.swift; do
    sed '/^#Preview(/,/^}/d' "$src" > "$tmp/${src:t}"
done
clang -isysroot "$sdk" -mmacosx-version-min=12.0 -c GomtpShim/GomtpShim.c -o "$tmp/shim.o"
swiftc -sdk "$sdk" -target "$(uname -m)-apple-macosx12.0" -D LOCAL_BUILD \
    -module-name SwiftMTP -import-objc-header SwiftMTP-Bridging-Header.h \
    "$tmp"/*.swift "$tmp/shim.o" lib/gomtp.dylib lib/libusb.dylib \
    -Xlinker -rpath -Xlinker @executable_path/../Frameworks -o "$out/MacOS/SwiftMTP"
for file in "$out"/Frameworks/*.dylib "$app"; do
    codesign --force --sign - "$file"
done
codesign --verify --deep --strict "$app"
ditto "$app" "/Applications/SwiftMTP Local.app"
