#!/bin/bash
# Make an isolated simulator build, without adding a QA entry point to the app.
set -eu
cd "$(dirname "$0")/.."
work="${1:?Pass an empty build directory on the verified build volume}"
mkdir -p "$work"
work=$(cd "$work" && pwd)
mkdir "$work/fixture"
cp -R HalfCam HalfCam.xcodeproj DevelopLive HalfCam.storekit "$work/fixture/"
ln -s "$PWD/vendor" "$work/fixture/vendor"
mkdir -p "$work/fixture/docs/film-guide"
ln -s "$PWD/docs/film-guide/prints" "$work/fixture/docs/film-guide/prints"
cat scripts/StereoQA.swift >> "$work/fixture/HalfCam/Album/StereoPrinter.swift"
cd "$work/fixture"
sed -i '' 's/^            RootView()$/            StereoQA()/' HalfCam/HalfCamApp.swift
sed -i '' '/try await PHPhotoLibrary.shared().performChanges/i\
        try await StereoQA.validate(kind, still, movie)
' HalfCam/Album/StereoExport.swift
xcodebuild -project HalfCam.xcodeproj -scheme HalfCam -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$work/dd" COMPILER_INDEX_STORE_ENABLE=NO CODE_SIGNING_ALLOWED=NO build
