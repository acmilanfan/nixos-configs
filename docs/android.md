# Android development on mac-home

Run `sup` from this checkout to install Android Studio and the Android
command-line tools from the locked Homebrew tap. Open a new login shell and
run `android-setup` as your normal user. Review the SDK terms when prompted.
Run setup once per Mac and again if SDK components are missing. It leaves
existing virtual devices in place. Regular rebuilds skip SDK downloads.

Studio, Gradle and the terminal share `~/Library/Android/sdk` (`ANDROID_HOME`).
If Studio asks for a location on first launch, select this existing SDK.
The Mac sets `STUDIO_GRADLE_JDK` to Nix's Java 21 for Studio launches:
wd-frontend's Gradle 8.7 cannot run with Studio's bundled Java 25.
Quit and reopen Studio after changing this setting.
The setup command specifies API 36, Build Tools 34.0.0, and the Google APIs
ARM64 image. Google supplies current revisions of the emulator, platform
tools, command-line tools and image. `flake.lock` pins the Homebrew cask
definitions; SDK revisions and changes made in Studio can vary.

Keep the casks declared while using this setup. Darwin's Homebrew cleanup
uses `zap`: removing the casks can also remove `~/.android` and the SDK.
Back up device state and keys before removing them or switching to an older
configuration that omits them.

## Run wd-frontend

Start **Pixel_9_Pro_API_36** in Studio's Device Manager or run
`emulator @Pixel_9_Pro_API_36` in a separate terminal. Wait for Android to boot.
From `~/Projects/wd-frontend`:

1. Start `VITE_NATIVE_BACKEND_URL=https://YOUR-QA-HOST yarn dev --host 127.0.0.1`
   and leave it running. Substitute the development API origin from the
   project's `VITE_BACKEND_URL`. The native client otherwise defaults to
   production even when Vite runs in development mode.
2. In another terminal in the same project, run `yarn android:reverse`
   to connect the emulator's localhost:3000 to Vite. Repeat after a restart.
   With several devices connected, use `adb devices` and
   `adb -s SERIAL reverse tcp:3000 tcp:3000` for the intended emulator.
3. Run `yarn capacitor:android:dev` to build, sync and open the Android
   project. Select the Pixel and press **Run**. Use the Gradle wrapper
   checked into the app; an Android Gradle plugin upgrade is a separate change.

Check `emulator -accel-check`, `emulator -list-avds`, and `adb devices` if
the Pixel is missing. Run `bash tests/android-setup/test.sh` from the
configuration checkout to exercise provisioning without a real SDK.

If the login page renders with an offline banner, check the WebView's
`/health` request. The API must allow `http://localhost:3000` for live
reload. `adb reverse` connects the device to Vite; it cannot change the
backend's CORS policy.
