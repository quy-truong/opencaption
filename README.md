# OpenCaption

OpenCaption turns meeting playback into captions. This development build targets macOS 26 with Apple on-device speech recognition and translation. Japanese to English is the initial configuration. Select Whisper Local to use the multilingual Whisper Base model. Install the local runtime with `brew install whisper.cpp`; the app prompts to download the model when needed. The Apple Intelligence preset is available when the system model is enabled and supported.

## Build locally on macOS

Install Xcode with the macOS 26 SDK. From the checkout, run:

```sh
./scripts/package-macos.sh
open dist/OpenCaption.app
```

The build creates an app and a DMG in `dist/`. To build and install the app in Finder’s Applications folder, run `./scripts/install-macos.sh`. For a user-only install, run `OPENCAPTION_INSTALL_DIR="$HOME/Applications" ./scripts/install-macos.sh`.

### Set up signing for local rebuilds

In Xcode, add your Apple Account under **Settings → Accounts**, select your team, and use **Manage Certificates** to create an **Apple Development** certificate if your team supports it. The Mac needs the certificate and its private key in Keychain.

The scripts use the Apple Development identity automatically when there is exactly one. If you have several signing identities, select the same one each time:

```sh
security find-identity -v -p codesigning
OPENCAPTION_SIGN_IDENTITY="YOUR_IDENTITY_HASH" ./scripts/install-macos.sh
```

Replace `YOUR_IDENTITY_HASH` with the hash printed by the first command. With no Apple Development identity available, the script uses ad hoc signing. macOS may request recording permission again after an ad hoc rebuild. When switching from ad hoc signing to your development identity, grant permission to the newly signed app. Keep using the same signing team and app bundle ID for subsequent builds.

Choose the audio source and grant the requested system permissions. On a new language pair, macOS prompts to download translation resources if needed. Choose **Open recorded audio** from the settings menu to exercise the pipeline with an audio file instead of meeting playback.

ScreenCaptureKit requests screen and system audio access. OpenCaption registers an audio output, excludes its own audio, and does not register a video or microphone output. Apple provides the language resources and handles its download dialog.

This is a development build. The current recognition task can end during a long session and can be restarted with Start. A separate translation model and distribution signing are pending.

## Windows development build

The Windows desktop source lives in `windows/OpenCaption`. It uses WPF, WASAPI playback loopback, and Whisper Local. It accepts a recorded audio file for testing. Japanese → English is the default. The prototype translates into English with Whisper's local speech translation and can display the original transcript alongside it. Selecting **Original only** transcribes without translation.

Windows currently captures the default output device, which can include multiple apps. Per-app capture, additional translation targets such as Vietnamese, and a separate offline translation engine are pending. Apple Intelligence and its glossary workflow are macOS features.

### Build on Windows

Install the .NET 10 SDK. From PowerShell in the checkout:

```powershell
.\scripts\package-windows.ps1
.\dist\windows\win-x64\OpenCaption.exe
```

The publish output includes the .NET runtime and the matching [whisper.cpp](https://github.com/ggml-org/whisper.cpp/releases/tag/b5907) CPU build. Use `-Runtime win-arm64` to target Windows on ARM. The script verifies the Whisper archive checksum. To package a different runtime, pass `-WhisperDirectory "C:\path\to\whisper-runtime"` with `whisper-cli.exe` and its DLLs in that directory. On the first session, the app asks to download the multilingual Base model and validates it before reuse. Playback frames are piped to Whisper in memory. Saved transcripts are UTF-8 text.

Run `.\scripts\install-windows.ps1` to build OpenCaption, create shortcuts in the current user's Start menu and Desktop, and launch the app from `dist\windows`. On Windows on ARM, pass `-Runtime win-arm64`. This mode works without Inno Setup. Keep the published files in place so the shortcut can find them, and install the matching Visual C++ Redistributable separately if it is missing.

With Inno Setup 6.3 or newer on the build machine, pass `-Installer` to `install-windows.ps1` to build and launch the installer, or to `package-windows.ps1` to just create it. The output is `dist\windows\OpenCaption-Setup-win-x64.exe` (or `OpenCaption-Setup-win-arm64.exe`). The installer includes the Microsoft Visual C++ Redistributable and may ask for administrator approval when it needs to update the runtime. It adds OpenCaption to the current user's Start menu and Desktop. Users running the prebuilt installer do not need Git, the .NET SDK, or Inno Setup.
