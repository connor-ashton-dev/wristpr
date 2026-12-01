#!/bin/sh
# Builds BlackHole (GPL-3.0, in the Driver/BlackHole submodule) renamed to "Wristpr", into $1/Wristpr.driver.
# "Wristpr" is an input-only mic. A hidden output-only twin, "Wristpr Mirror", is what the Mac app
# plays into; BlackHole routes everything played there to the mic.
set -eu
out=$1
cd "$(dirname "$0")"
git submodule update --init BlackHole

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Start from a clean environment: Xcode runs this inside the app's own build, whose settings would leak in.
# BlackHole's project names its author's signing team, so sign ad hoc with no team instead.
if ! env -i PATH="$PATH" HOME="$HOME" xcodebuild -project BlackHole/BlackHole.xcodeproj -target BlackHole -configuration Release \
  CONFIGURATION_BUILD_DIR="$work" OBJROOT="$work/obj" \
  PRODUCT_NAME=Wristpr PRODUCT_BUNDLE_IDENTIFIER=dev.wristpr.driver \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= \
  GCC_PREPROCESSOR_DEFINITIONS='$GCC_PREPROCESSOR_DEFINITIONS
  kDriver_Name=\"Wristpr\" kPlugIn_BundleID=\"dev.wristpr.driver\" kHas_Driver_Name_Format=false
  kDevice_Name=\"Wristpr\" kDevice_HasInput=true kDevice_HasOutput=false kDevice_IsHidden=false
  kDevice2_Name=\"Wristpr\ Mirror\" kDevice2_HasInput=false kDevice2_HasOutput=true kDevice2_IsHidden=true' \
  build >"$work/build.log" 2>&1; then
  tail -30 "$work/build.log"
  echo "The Wristpr driver failed to build. The end of the build log is above." >&2
  exit 1
fi

mkdir -p "$out"
rm -rf "$out/Wristpr.driver"
cp -R "$work/Wristpr.driver" "$out/"
