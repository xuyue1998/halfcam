#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ENG="$ROOT/vendor/spektralab/src/engine"
METAL_AVAILABILITY_PATCH="$ROOT/vendor/spektralab/patches/ios-metal-availability.patch"
SIMULATOR_METAL_PATCH="$ROOT/vendor/spektralab/patches/ios-simulator-metal.patch"
FOREGROUND_METAL_PATCH="$ROOT/vendor/spektralab/patches/ios-foreground-metal.patch"
DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export DEVELOPER_DIR
IOS_MIN=17.0
MATH=(-fmetal-math-mode=safe -fmetal-math-fp32-functions=precise)
INCLUDES=(-I"$ENG/include" -I"$ENG/src" -I"$ENG/src/core" -I"$ENG/third_party/metal-cpp")
CXXFLAGS=(-std=c++20 -O2 -fPIC -fno-exceptions -fno-rtti -Wall -Wno-unused-parameter)

temp="${TMPDIR:-/tmp}/opencode"
mkdir -p "$temp"
work="$(mktemp -d "$temp/halfcam-spektra-build.XXXXXX")"
trap 'rm -rf "$work"' EXIT
cp -R "$ENG/third_party/metal-cpp" "$work/metal-cpp"
patch -s -F 0 -d "$work/metal-cpp" -p1 < "$METAL_AVAILABILITY_PATCH"

if [[ "${1:-}" == --metal-link-only ]]; then
  for sdk in iphoneos iphonesimulator; do
    archive="$ROOT/vendor/spektralab/ios/$sdk/libspektrafilm_engine.a"
    sdkroot="$(xcrun --sdk "$sdk" --show-sdk-path)"
    triple="arm64-apple-ios$IOS_MIN"
    if [[ "$sdk" == iphonesimulator ]]; then
      triple+="-simulator"
    fi
    xcrun --sdk "$sdk" clang++ "${CXXFLAGS[@]}" -I"$work/metal-cpp" "${INCLUDES[@]}" \
      -target "$triple" -isysroot "$sdkroot" \
      -c "$ENG/src/gpu/metal_impl.cpp" -o "$work/metal_impl.o"
    xcrun ar -p "$archive" metal_impl.o > "$work/linked.o"
    if ! cmp -s "$work/linked.o" "$work/metal_impl.o"; then
      xcrun --sdk "$sdk" clang++ "${CXXFLAGS[@]}" "${INCLUDES[@]}" \
        -target "$triple" -mios-version-min="$IOS_MIN" -isysroot "$sdkroot" \
        -c "$ENG/src/gpu/metal_impl.cpp" -o "$work/original.o"
      if ! cmp -s "$work/linked.o" "$work/original.o"; then
        echo "$sdk metal_impl.cpp does not reproduce the linked object" >&2
        exit 1
      fi
      cp "$archive" "$work/libspektrafilm_engine.a"
      xcrun ar rcs "$work/libspektrafilm_engine.a" "$work/metal_impl.o"
      mv "$work/libspektrafilm_engine.a" "$archive"
      echo "Updated $sdk Metal availability object"
    fi
  done
  exit
fi

collect_cpp() {
  local f
  shopt -s nullglob
  cpp=()
  for f in "$ENG"/src/core/*.cpp "$ENG"/src/pipeline/*.cpp; do
    case "$(basename "$f")" in
      windows_unported.cpp) continue ;;
    esac
    cpp+=("$f")
  done
  cpp+=("$1" "$ENG/src/gpu/metal_impl.cpp")
  shopt -u nullglob
}

prepare_gpu() {
  cp "$ENG/src/gpu/metal_gpu.cpp" "$work/metal_gpu.cpp"
  if [[ "$1" == iphonesimulator ]]; then
    patch -s -F 0 -d "$work" -p1 < "$SIMULATOR_METAL_PATCH"
  fi
  patch -s -F 0 -d "$work" -p1 < "$FOREGROUND_METAL_PATCH"
}

if [[ "${1:-}" == --gpu-only ]]; then
  for sdk in iphoneos iphonesimulator; do
    prepare_gpu "$sdk"
    out="$ROOT/vendor/spektralab/ios/$sdk"
    triple="arm64-apple-ios$IOS_MIN"
    if [[ "$sdk" == iphonesimulator ]]; then triple+="-simulator"; fi
    xcrun --sdk "$sdk" clang++ "${CXXFLAGS[@]}" -I"$work/metal-cpp" "${INCLUDES[@]}" \
      -I"$ENG/src/gpu" -target "$triple" -isysroot "$(xcrun --sdk "$sdk" --show-sdk-path)" \
      -c "$work/metal_gpu.cpp" -o "$work/metal_gpu.o"
    cp "$out/libspektrafilm_engine.a" "$work/"
    xcrun ar rcs "$work/libspektrafilm_engine.a" "$work/metal_gpu.o"
    mv "$work/libspektrafilm_engine.a" "$out/"
    cp "$work/metal_gpu.o" "$out/obj/"
  done
  exit
fi

build_one() {
  local sdk="$1" triple="$2" dest="$3"
  local sysroot out airs m air src obj
  sysroot="$(xcrun --sdk "$sdk" --show-sdk-path)"
  out="$ROOT/vendor/spektralab/ios/$dest"
  rm -rf "$out"
  mkdir -p "$out/air" "$out/obj"

  airs=()
  shopt -s nullglob
  for m in "$ENG"/src/shaders/*.metal; do
    air="$out/air/$(basename "$m" .metal).air"
    xcrun --sdk "$sdk" metal "${MATH[@]}" -target "air64-${triple#arm64-}" \
      -isysroot "$sysroot" -Werror -c "$m" -o "$air"
    airs+=("$air")
  done
  shopt -u nullglob
  xcrun --sdk "$sdk" metallib "${airs[@]}" -o "$out/spektrafilm.metallib"

  local objs=()
  local includes=(-I"$work/metal-cpp" "${INCLUDES[@]}" -I"$ENG/src/gpu")
  prepare_gpu "$sdk"
  collect_cpp "$work/metal_gpu.cpp"
  for src in "${cpp[@]}"; do
    obj="$out/obj/$(basename "$src" .cpp).o"
    xcrun --sdk "$sdk" clang++ "${CXXFLAGS[@]}" "${includes[@]}" \
      -target "$triple" -mios-version-min="$IOS_MIN" -isysroot "$sysroot" \
      -c "$src" -o "$obj"
    objs+=("$obj")
  done
  xcrun --sdk "$sdk" ar rcs "$out/libspektrafilm_engine.a" "${objs[@]}"
  echo "built $dest -> $out"
}

bundle_resources() {
  local dest="$ROOT/HalfCam/Resources/engine"
  rm -rf "$dest"
  mkdir -p "$dest/profiles"
  rsync -a --exclude 'spektrafilm.metallib' "$ENG/resources/" "$dest/"
  if [ -d "$ENG/resources_product/profiles" ]; then
    rsync -a "$ENG/resources_product/profiles/" "$dest/profiles/"
  fi
  if [ -f "$ENG/resources_product/neutral_print_filters.json" ]; then
    cp "$ENG/resources_product/neutral_print_filters.json" "$dest/neutral_print_filters.product.json"
  fi
  echo "resources -> $dest"
}

build_one iphoneos arm64-apple-ios$IOS_MIN iphoneos
build_one iphonesimulator arm64-apple-ios$IOS_MIN-simulator iphonesimulator
bundle_resources
cp "$ROOT/vendor/spektralab/ios/iphoneos/spektrafilm.metallib" "$ROOT/HalfCam/Resources/engine/spektrafilm.metallib"
echo done
