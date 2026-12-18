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

This is a development build. The current recognition task can end during a long session and can be restarted with Start. Windows, a separate translation model, and distribution signing are pending.
