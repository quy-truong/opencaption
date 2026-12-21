<img src="assets/opencaption-logo.png" alt="OpenCaption logo" width="120">

# OpenCaption

OpenCaption turns audio playing on your computer into live captions and can translate speech for meetings and videos. It supports macOS and Windows and can save transcripts as text.

![Bilingual live captions and conversation history in OpenCaption on macOS](assets/screenshots/macos-live-captions.png)

*Live Japanese and English captions with conversation history on macOS.*

![Glossary preview with preferred translations in OpenCaption on macOS](assets/screenshots/macos-glossary.png)

*Glossary preview showing preferred translations for software release terms.*

## Build and install

Run the command for your operating system from the root of the project.

### macOS

Install Xcode with the macOS 26 SDK. To use Whisper, install the CLI with `brew install whisper.cpp`. Then run:

```sh
./scripts/install-macos.sh
```

The script installs the .NET 10 SDK locally if it is missing, then builds OpenCaption and installs it in Applications.

#### Allow screen and system audio recording

1. Open OpenCaption from **Applications**, select a playback source, and click **Start**.
2. In **System Settings → Privacy & Security → Screen & System Audio Recording**, turn on **OpenCaption** in the **Screen & System Audio Recording** list. If OpenCaption is missing, click **+** and select **OpenCaption.app** from **Applications**.
3. If macOS asks you to quit and reopen OpenCaption, do so before clicking **Start** again.

After rebuilding, quit OpenCaption. In the same settings pane, select the old **OpenCaption** entry and click **−** below the list. Then open the newly built app from **Applications**, click **Start**, and grant the recording permission again.

### Windows

Run this command in PowerShell:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\install-windows.ps1 -Runtime win-x64
```

On Windows on ARM, replace `win-x64` with `win-arm64`. The script installs the .NET 10 SDK through WinGet if it is missing, then builds and opens OpenCaption and creates shortcuts on the Desktop and in the Start menu. If WinGet is unavailable, install the .NET 10 SDK manually. If Windows is missing the matching Visual C++ Redistributable, install it before using Whisper.

## Transcription and translation models

| OS | Mode | Speech to text | Translation |
| --- | --- | --- | --- |
| macOS | Apple Native | Apple Speech | Apple Translation |
| macOS | Apple Intelligence | Apple Speech | Apple Translation, then Apple Intelligence refines the translation and applies the glossary |
| macOS and Windows | Whisper + M2M100 | Whisper multilingual Base | M2M100 418M INT8, with optional glossary terms |
| macOS and Windows | ReazonSpeech + M2M100 | ReazonSpeech k2-v2 INT8 (Japanese only) | M2M100 418M INT8, with optional glossary terms |

ReazonSpeech downloads about 154 MB of recognition models on first use. The packaged sherpa-onnx helper keeps the Japanese recognizer loaded during a session.

Windows defaults to Whisper + M2M100. macOS defaults to Apple Intelligence when available and to Whisper + M2M100 otherwise. The install scripts package ONNX Runtime and the tokenizer library. OpenCaption downloads the selected translation model the first time you translate, then reuses it offline. M2M100 downloads about 466 MiB. To transcribe without translation, choose the same source and target on macOS or **Original only** on Windows.

To use preferred terms on Windows, open **Glossary**, save a Markdown table, and select **Use for translation** before pressing **Start**. Put the spoken term in the first column. Use a heading such as `Preferred English` or `Preferred Vietnamese` for each target language, or `Preferred translation` for a shared column. A `Meaning` column can hold notes. OpenCaption applies the saved terms when they match the Whisper transcript.

## License

MIT License

Copyright (c) 2026 OpenCaption contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
