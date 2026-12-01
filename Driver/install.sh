#!/bin/sh
# Builds BlackHole (GPL-3.0, in the Driver/BlackHole submodule) renamed to "Wristpr" and installs it.
# "Wristpr" is an input-only mic. A hidden output-only twin, "Wristpr Mirror", is what the Mac
# app plays into; BlackHole routes everything played there to the mic.
set -eu
cd "$(dirname "$0")"
git submodule update --init BlackHole

build=$(mktemp -d)
xcodebuild -project BlackHole/BlackHole.xcodeproj -target BlackHole -configuration Release CONFIGURATION_BUILD_DIR="$build" OBJROOT="$build/obj" \
  PRODUCT_NAME=Wristpr PRODUCT_BUNDLE_IDENTIFIER=dev.wristpr.driver CODE_SIGN_IDENTITY=- \
  GCC_PREPROCESSOR_DEFINITIONS='$GCC_PREPROCESSOR_DEFINITIONS
  kDriver_Name=\"Wristpr\" kPlugIn_BundleID=\"dev.wristpr.driver\" kHas_Driver_Name_Format=false
  kDevice_Name=\"Wristpr\" kDevice_HasInput=true kDevice_HasOutput=false kDevice_IsHidden=false
  kDevice2_Name=\"Wristpr\ Mirror\" kDevice2_HasInput=false kDevice2_HasOutput=true kDevice2_IsHidden=true' \
  build >/dev/null

echo "Installing to /Library/Audio/Plug-Ins/HAL (asks for your password)…"
sudo rm -rf /Library/Audio/Plug-Ins/HAL/Wristpr.driver
sudo cp -R "$build/Wristpr.driver" /Library/Audio/Plug-Ins/HAL/
sudo killall coreaudiod
rm -rf "$build"
echo "Done. Pick \"Wristpr\" as the microphone in your dictation app."
