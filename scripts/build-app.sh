#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

version=v1.19.34
age_version=v1.4.0
case "$(uname -m)" in
  arm64) arch=arm64; digest=1a7a20eca63fbbaec90137717465bfde488d0db2a3a79b8fadebf9b2545b6e4c
    age_digest=4df1e454ac5385da12332df159e74c1c834cd59aac80dc084d0dcac3a9ce4876 ;;
  x86_64) arch=amd64; digest=089b033be801ff365b6558851115238b443b237433aa0841bc3fa41ad75a3927
    age_digest=1e85787809b37cd1917f67029f47f47ee9c9940545beb1f60e08ee5feac3fade ;;
  *) printf 'Unsupported macOS CPU architecture.\n' >&2; exit 1 ;;
esac
configuration=${1:-release}
case "$configuration" in debug|release) ;; *) printf 'Use debug or release.\n' >&2; exit 1 ;; esac

cache=".build/clash-min-assets"
archive="$cache/mihomo-darwin-$arch-$version.gz"
mkdir -p "$cache" dist
temporary="$(mktemp -d "dist/.clash-min.XXXXXXXX")"
trap 'rm -rf "$temporary"' EXIT
app="$temporary/Clash Mini.app"
destination="dist/Clash Mini.app"
resources="$app/Contents/Resources"
mkdir -p "$resources/GeoData" "$resources/Licenses" "$app/Contents/MacOS"

download() {
  local url="$1" target="$2"
  if [[ ! -s "$target" ]]; then
    local part
    part="$(mktemp "$target.XXXXXXXX")"
    if ! curl --fail --silent --show-error --location --retry 2 --max-time 180 --output "$part" "$url"; then
      rm -f "$part"
      return 1
    fi
    mv -f "$part" "$target"
  fi
}

download "https://github.com/MetaCubeX/mihomo/releases/download/$version/$(basename "$archive")" "$archive"
printf '%s  %s\n' "$digest" "$archive" | shasum -a 256 -c -
gzip -dc "$archive" > "$resources/mihomo"
chmod 755 "$resources/mihomo"

age_archive="$cache/age-$age_version-darwin-$arch.tar.gz"
download "https://github.com/FiloSottile/age/releases/download/$age_version/$(basename "$age_archive")" "$age_archive"
printf '%s  %s\n' "$age_digest" "$age_archive" | shasum -a 256 -c -
tar -xOf "$age_archive" age/age > "$resources/age"
tar -xOf "$age_archive" age/LICENSE > "$resources/Licenses/Age.txt"
chmod 755 "$resources/age"

geo=https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest
download "$geo/country-lite.mmdb" "$cache/country.mmdb" & p1=$!
download "$geo/geoip.metadb" "$cache/geoip.metadb" & p2=$!
download "$geo/geoip.dat" "$cache/geoip.dat" & p3=$!
download "$geo/geosite.dat" "$cache/geosite.dat" & p4=$!
download "$geo/GeoLite2-ASN.mmdb" "$cache/ASN.mmdb" & p5=$!
download "https://raw.githubusercontent.com/MetaCubeX/mihomo/$version/LICENSE" "$cache/mihomo-license" & p6=$!
swift build -c "$configuration"
wait "$p1" "$p2" "$p3" "$p4" "$p5" "$p6"
for name in country.mmdb geoip.metadb geoip.dat geosite.dat ASN.mmdb; do
  test -s "$cache/$name"
  cp "$cache/$name" "$resources/GeoData/"
done
cp "$cache/mihomo-license" "$resources/Licenses/Mihomo.txt"
cp .build/checkouts/Yams/LICENSE "$resources/Licenses/Yams.txt"
cp "$(swift build --show-bin-path -c "$configuration")/ClashMin" "$app/Contents/MacOS/clash-min"
cp scripts/Info.plist "$app/Contents/"
iconset="$temporary/AppIcon.iconset"
mkdir -p "$iconset"
swift scripts/draw-app-icon.swift "$iconset"
iconutil -c icns "$iconset" -o "$resources/AppIcon.icns"
for language in en zh-Hans; do
  mkdir -p "$resources/$language.lproj"
  cp "scripts/Localizations/$language.lproj/Localizable.strings" "$resources/$language.lproj/"
done
codesign --force --sign - "$resources/mihomo"
codesign --force --sign - "$resources/age"
codesign --force --sign - "$app"
codesign --verify --strict --deep "$app"
previous="$destination"
legacy="dist/clash-min.app"
if [[ ! -e "$destination" && -f "$legacy/Contents/Info.plist" ]]; then
  legacy_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$legacy/Contents/Info.plist" 2>/dev/null || true)
  if [[ "$legacy_id" == local.clash-min.app ]]; then previous="$legacy"; fi
fi
if [[ -e "$previous" ]]; then
  mv "$previous" "$temporary/previous.app"
fi
if ! mv "$app" "$destination"; then
  if [[ -e "$temporary/previous.app" ]]; then mv "$temporary/previous.app" "$previous"; fi
  exit 1
fi
printf 'Built %s/%s\n' "$PWD" "$destination"
