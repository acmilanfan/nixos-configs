#!/usr/bin/env bash
# Run interactively after sup. Studio and Gradle share the user's writable SDK.
set -euo pipefail

export ANDROID_HOME="$HOME/Library/Android/sdk"
name=Pixel_9_Pro_API_36
image='system-images;android-36;google_apis;arm64-v8a'
avd="${ANDROID_AVD_HOME:-${ANDROID_USER_HOME:-$HOME/.android}/avd}/$name"

tools="$ANDROID_HOME/cmdline-tools/latest/bin"
sdk_ready() {
  [[ -x "$tools/avdmanager" && -x "$ANDROID_HOME/platform-tools/adb" &&
     -x "$ANDROID_HOME/emulator/emulator" && -x "$ANDROID_HOME/build-tools/34.0.0/aapt2" &&
     -f "$ANDROID_HOME/platforms/android-36/android.jar" && -f "$ANDROID_HOME/${image//;/\/}/system.img" ]]
}

if ! sdk_ready; then
  # Homebrew's sdkmanager defaults to the Homebrew prefix. Bootstrap the SDK's
  # own command-line tools so avdmanager can find the downloaded system image.
  mkdir -p "$ANDROID_HOME"
  sdkmanager --sdk_root="$ANDROID_HOME" \
    'cmdline-tools;latest' platform-tools emulator \
    'platforms;android-36' 'build-tools;34.0.0' "$image"
  if ! sdk_ready; then
    echo "SDK incomplete. Check the package and license messages above." >&2
    exit 1
  fi
fi

if [[ -f "$avd.ini" && -f "$avd.avd/config.ini" ]]; then
  echo "Keeping existing $name."
elif [[ -e "$avd.ini" || -e "$avd.avd" ]]; then
  echo "Incomplete or relocated $name. Check Device Manager before retrying." >&2
  exit 1
else
  "$tools/avdmanager" create avd \
    -n "$name" -k "$image" -d pixel_9_pro <<<no
fi
echo "Start with: emulator @$name"
