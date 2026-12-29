#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export PYTHONDONTWRITEBYTECODE=1
metadata() { python3 Scripts/release_metadata.py "$@"; }
case "${1:-}" in
  --check|--sync) metadata "$1"; exit ;;
esac
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
build=$(plutil -extract CFBundleVersion raw Info.plist)
if (( $# != 0 )) && [[ $# != 2 || "$1" != "$version" || "${2:-}" != "$build" ]]; then
  echo "Expected $version ($build) from Info.plist" >&2
  exit 1
fi
python3 Scripts/test_release_metadata.py
metadata --sync
stage=$(mktemp -d /private/tmp/api-quota-release.XXXXXX)
trap 'rm -rf "$stage"' EXIT
app="$stage/余刻.app"
bin=Contents/MacOS/APIQuotaDashboard
archive="$stage/APIQuotaDashboard-v$version-build$build.zip"
xcrun swift test --scratch-path "$stage/tests"
case "${API_QUOTA_BUILD:-xcode}" in
  xcode)
    flags=()
    if [[ "${API_QUOTA_DISABLE_SWIFT_SANDBOX:-}" == 1 ]]; then
      flags+=("OTHER_SWIFT_FLAGS=\$(inherited) -disable-sandbox")
    fi
    xcodebuild -project APIQuotaDashboard.xcodeproj -scheme APIQuotaDashboard \
      -destination generic/platform=macOS -configuration Release -derivedDataPath "$stage/derived" \
      ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO \
      ${flags[@]+"${flags[@]}"} build
    ditto --norsrc "$stage/derived/Build/Products/Release/余刻.app" "$app"
    ;;
  swiftc)
    installed=/Applications/余刻.app
    codesign --verify --deep --strict "$installed"
    resources="$app/Contents/Resources"
    mkdir -p "$resources" "$app/Contents/MacOS"
    cp Info.plist "$app/Contents/"
    cp "$installed/Contents/Resources/"{Assets.car,APIQuotaDashboard.icns} "$resources/"
    cp -R Sources/APIQuotaDashboard/BrandMarks "$resources/"
    cp Resources/APIQuotaDashboardDark.icns "$resources/"
    for arch in arm64 x86_64; do
      xcrun swiftc -swift-version 5 -O -whole-module-optimization -parse-as-library \
        -target "$arch-apple-macosx13.0" -module-name APIQuotaDashboard \
        Sources/APIQuotaDashboard/*.swift -o "$stage/$arch"
    done
    lipo -create "$stage/arm64" "$stage/x86_64" -output "$app/$bin"
    ;;
  *) echo "Unknown API_QUOTA_BUILD" >&2; exit 1 ;;
esac
xattr -cr "$app"
codesign --force --deep --sign - "$app"
codesign --verify --deep --strict "$app"
python3 -m zipfile -c "$archive" "$app"
unzip -tq "$archive"
ditto -x -k "$archive" "$stage/verify"
verified="$stage/verify/余刻.app"
diff -qr "$app" "$verified"
codesign --verify --deep --strict "$verified"
lipo -archs "$verified/$bin" | grep -Eq '^(arm64 x86_64|x86_64 arm64)$'
for asset in Assets.car APIQuotaDashboard.icns APIQuotaDashboardDark.icns; do
  test -s "$verified/Contents/Resources/$asset"
done
legacy=80d3d3e5ed573cdb10f23b09323278be562a267c6c4ab826c725817f0babeb52
[[ "$(shasum -a 256 "$verified/Contents/Resources/APIQuotaDashboard.icns")" != "$legacy"* ]]
metadata --publish "$archive"
