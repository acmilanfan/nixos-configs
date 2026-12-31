#!/usr/bin/env bash
set -euo pipefail

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/test home" PATH="$tmp:$PATH"
unset ANDROID_HOME ANDROID_SDK_ROOT ANDROID_AVD_HOME ANDROID_USER_HOME
sdk="$HOME/Library/Android/sdk"
avd="$HOME/.android/avd/Pixel_9_Pro_API_36"
mkdir -p "$sdk/cmdline-tools/latest/bin" "$sdk/platform-tools" "$sdk/emulator" \
  "$sdk/build-tools/34.0.0" "$sdk/platforms/android-36" "$sdk/system-images/android-36/google_apis/arm64-v8a"

# Simulate package installation and record the actual SDK and device requests.
cat > "$tmp/sdkmanager" <<'EOF'
#!/usr/bin/env bash
set -eu
[[ $ANDROID_HOME == "$HOME/Library/Android/sdk" ]]
printf '%s\n' "$@" > "$HOME/packages"
if read -r answer; then echo "Unexpected license input: $answer" >&2; exit 1; fi
[[ ${SDK_STATUS:-0} == 0 ]] || exit 1
[[ ${DECLINE:-0} == 0 ]] || exit 0
cd "$ANDROID_HOME"
touch platform-tools/adb emulator/emulator build-tools/34.0.0/aapt2 \
  platforms/android-36/android.jar system-images/android-36/google_apis/arm64-v8a/system.img
chmod +x platform-tools/adb emulator/emulator build-tools/34.0.0/aapt2
EOF
cat > "$sdk/cmdline-tools/latest/bin/avdmanager" <<'EOF'
#!/usr/bin/env bash
set -eu
echo "$*" >> "$HOME/creates"
dir="$HOME/.android/avd/Pixel_9_Pro_API_36"
mkdir -p "$dir.avd"
touch "$dir.ini" "$dir.avd/config.ini"
EOF
chmod +x "$tmp/sdkmanager" "$sdk/cmdline-tools/latest/bin/avdmanager"
setup() { bash darwin/scripts/android-setup.sh </dev/null; }

setup
grep -Fxq -- "--sdk_root=$sdk" "$HOME/packages"
for package in platform-tools emulator 'platforms;android-36' 'build-tools;34.0.0' \
  'system-images;android-36;google_apis;arm64-v8a'; do
  grep -Fxq "$package" "$HOME/packages"
done
grep -q 'pixel_9_pro' "$HOME/creates"
echo saved > "$avd.avd/userdata"
SDK_STATUS=1 setup # No network required when everything is installed.
[[ $(wc -l < "$HOME/creates") -eq 1 ]]
grep -qx saved "$avd.avd/userdata"

rm "$avd.ini"
if setup; then echo 'Accepted an incomplete AVD' >&2; exit 1; fi
grep -qx saved "$avd.avd/userdata"
mv "$avd.avd" "$avd.backup"
rm "$sdk/platform-tools/adb"
if SDK_STATUS=1 setup; then echo 'Ignored SDK failure' >&2; exit 1; fi
if DECLINE=1 setup; then echo 'Ignored missing adb after license refusal' >&2; exit 1; fi
[[ $(wc -l < "$HOME/creates") -eq 1 ]]
echo "Android setup tests passed"
