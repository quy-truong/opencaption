# OpenCaption

OpenCaption turns audio playing on your computer into live captions and can translate speech for meetings and videos. It supports macOS and Windows and can save transcripts as text.

![Bilingual live captions and conversation history in OpenCaption on macOS](assets/screenshots/macos-live-captions.png)

![Glossary preview with preferred translations in OpenCaption on macOS](assets/screenshots/macos-glossary.png)

## Build and install

Run the command for your operating system from the root of the project.

### macOS

Install Xcode with the macOS 26 SDK, then run:

```sh
./scripts/install-macos.sh
```

The script builds OpenCaption and installs it in Applications.

### Windows

Run this command in PowerShell:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\install-windows.ps1 -Runtime win-x64
```

On Windows on ARM, replace `win-x64` with `win-arm64`. The script installs the .NET 10 SDK through WinGet if it is missing, then builds and opens OpenCaption and creates shortcuts on the Desktop and in the Start menu. If WinGet is unavailable, install the .NET 10 SDK manually. If Windows is missing the matching Visual C++ Redistributable, install it before using Whisper.

On Windows, Whisper transcribes the audio and M2M100 translates the transcript locally. Select a **Target language** and press **Start** to download the M2M100 418M INT8 model on first use (about 466 MiB). Later sessions can translate offline. Select **Original only** to transcribe without downloading the translation model. The build includes the translation runtime and tokenizer.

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
