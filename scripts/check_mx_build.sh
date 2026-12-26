#!/bin/bash
# Build a disposable fixture outside the checkout. No QA hooks in the app target.
set -eu
cd "$(dirname "$0")/.."
work="${1:?Pass a fresh build path on the verified DATA volume}"
mkdir -p "$work"
work=$(cd "$work" && pwd)
mkdir "$work/fixture"
cp -R HalfCam HalfCam.xcodeproj DevelopLive HalfCam.storekit "$work/fixture/"
ln -s "$PWD/vendor" "$work/fixture/vendor"
mkdir -p "$work/fixture/docs/film-guide"
ln -s "$PWD/docs/film-guide/prints" "$work/fixture/docs/film-guide/prints"
file="$work/fixture/HalfCam/Camera/CameraView.swift"
cat scripts/MXQA.swift >> "$file"
sed -i '' '/^struct CameraView: View {/a\
    @State private var mxTestSize: CGSize?
s/^            liveCamera$/            liveCamera.task { await exerciseMX() }.frame(width: mxTestSize?.width, height: mxTestSize?.height).clipped().scaleEffect(mxTestSize == nil ? 1 : 0.48, anchor: .topLeading)/' "$file"
grep -q 'liveCamera.task' "$file"
cd "$work/fixture"
xcodebuild -project HalfCam.xcodeproj -scheme HalfCam -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$work/dd" \
  COMPILER_INDEX_STORE_ENABLE=NO CODE_SIGNING_ALLOWED=NO ARCHS=arm64 build
