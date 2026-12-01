#!/bin/sh
# Installs the Wristpr virtual mic without the app. The app's Microphone page does the same thing.
set -eu
cd "$(dirname "$0")"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
./build.sh "$out"

echo "Installing to /Library/Audio/Plug-Ins/HAL (asks for your password)…"
sudo rm -rf /Library/Audio/Plug-Ins/HAL/Wristpr.driver
sudo cp -R "$out/Wristpr.driver" /Library/Audio/Plug-Ins/HAL/
# Core Audio restarts on its own; killall only fails if it happens to be between restarts.
sudo killall coreaudiod || true
echo "Done. Pick \"Wristpr\" as the microphone in your dictation app."
