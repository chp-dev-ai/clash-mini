#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

app="dist/Clash Mini.app"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  printf 'Expected a MAJOR.MINOR.PATCH app version, got %s.\n' "$version" >&2
  exit 1
fi

architecture=$(lipo -archs "$app/Contents/MacOS/clash-min")
case "$architecture" in
  arm64|x86_64) ;;
  *) printf 'Expected a single arm64 or x86_64 executable, got %s.\n' "$architecture" >&2; exit 1 ;;
esac
executables=(Contents/MacOS/clash-min Contents/Resources/mihomo Contents/Resources/age)
for executable in "${executables[@]}"; do
  test -x "$app/$executable"
  lipo "$app/$executable" -verify_arch "$architecture"
done
codesign --verify --deep --strict "$app"

filename="Clash-Mini-$version-$architecture.dmg"
temporary=$(mktemp -d dist/.clash-mini-dmg.XXXXXXXX)
contents="$temporary/contents"
mountpoint="$temporary/mounted"
image="$temporary/$filename"
mounted=false

cleanup() {
  if [[ "$mounted" == true ]]; then
    hdiutil detach "$mountpoint" >&2 || return 1
  fi
  rm -rf "$temporary"
}
trap cleanup EXIT

mkdir "$contents" "$mountpoint"
ditto "$app" "$contents/Clash Mini.app"
ln -s /Applications "$contents/Applications"
hdiutil create -srcfolder "$contents" -volname 'Clash Mini' -fs HFS+ -format UDZO "$image" >&2
hdiutil verify "$image" >&2
hdiutil attach "$image" -readonly -nobrowse -mountpoint "$mountpoint" >&2
mounted=true

packaged="$mountpoint/Clash Mini.app"
codesign --verify --deep --strict "$packaged"
test "$(readlink "$mountpoint/Applications")" = /Applications
for executable in "${executables[@]}"; do
  test -x "$packaged/$executable"
  cmp "$app/$executable" "$packaged/$executable"
done

hdiutil detach "$mountpoint" >&2
mounted=false
mv -f "$image" "dist/$filename"
printf '%s\n' "dist/$filename"
