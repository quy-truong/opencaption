[CmdletBinding()]
param(
    [ValidateSet('win-x64', 'win-arm64')]
    [string]$Runtime = 'win-x64',
    [string]$WhisperDirectory,
    [switch]$Installer,
    [string]$InnoCompiler
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if ($env:OS -ne 'Windows_NT') { throw 'Run this script on Windows.' }

$dotnet = Get-Command dotnet -ErrorAction SilentlyContinue
if (-not $dotnet) { throw 'Install the .NET 10 SDK for Windows, then rerun this script.' }
$sdkVersions = & $dotnet.Source --list-sdks
if ($LASTEXITCODE -ne 0 -or -not ($sdkVersions -match '^10\.')) {
    throw 'The .NET 10 SDK is required to build OpenCaption for Windows.'
}

if ($WhisperDirectory) {
    $WhisperDirectory = (Resolve-Path -LiteralPath $WhisperDirectory).Path
    if (-not (Test-Path -LiteralPath (Join-Path $WhisperDirectory 'whisper-cli.exe') -PathType Leaf)) {
        throw 'WhisperDirectory must contain whisper-cli.exe and its runtime DLLs.'
    }
}

if ($Installer -and -not $InnoCompiler) {
    $command = Get-Command ISCC.exe -ErrorAction SilentlyContinue
    if ($command) {
        $InnoCompiler = $command.Source
    } else {
        foreach ($directory in @(${env:ProgramFiles(x86)}, $env:ProgramFiles, (Join-Path $env:LOCALAPPDATA 'Programs'))) {
            if (-not $directory) { continue }
            $candidate = Join-Path $directory 'Inno Setup 6\ISCC.exe'
            if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                $InnoCompiler = $candidate
                break
            }
        }
    }
}
if ($Installer -and (-not $InnoCompiler -or -not (Test-Path -LiteralPath $InnoCompiler -PathType Leaf))) {
    throw 'Install Inno Setup 6 or pass -InnoCompiler with the path to ISCC.exe.'
}

$project = Join-Path $root 'windows\OpenCaption\OpenCaption.csproj'
$output = Join-Path $root 'dist\windows'
$publish = Join-Path $output $Runtime
$stage = Join-Path $output ('.publish-' + [guid]::NewGuid().ToString('N'))
$downloads = Join-Path $output ('.dependencies-' + [guid]::NewGuid().ToString('N'))
$architecture = if ($Runtime -eq 'win-arm64') { 'arm64' } else { 'x64' }
[void](New-Item -ItemType Directory -Path $stage -Force)

try {
    [void](New-Item -ItemType Directory -Path $downloads)
    if (-not $WhisperDirectory) {
        $release = 'https://github.com/ggml-org/whisper.cpp/releases/download/b5907'
        if ($architecture -eq 'arm64') {
            $asset = 'whisper-bin-win-cpu-arm64.zip'
            $expectedHash = '4e522946827dcbc517d3cd7ee8d6cfe760e8143076924ac8513622694aa3ccfd'
        } else {
            $asset = 'whisper-bin-x64.zip'
            $expectedHash = 'ecca07b277d943e9b9f4712856a144b857271a6b333104e511e1988e80db582b'
        }
        $archive = Join-Path $downloads $asset
        Invoke-WebRequest -UseBasicParsing -Uri "$release/$asset" -OutFile $archive
        if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $expectedHash) {
            throw "Whisper archive checksum does not match: $asset"
        }
        $extracted = Join-Path $downloads 'whisper'
        Expand-Archive -LiteralPath $archive -DestinationPath $extracted
        $WhisperDirectory = Join-Path $extracted 'Release'
        if (-not (Test-Path -LiteralPath (Join-Path $WhisperDirectory 'whisper-cli.exe') -PathType Leaf)) {
            throw "The Whisper archive does not contain Release\whisper-cli.exe: $asset"
        }
        $licenseUri = 'https://raw.githubusercontent.com/ggml-org/whisper.cpp/5eaee0cc9024eb9e9a99469199920c8b7f5cb9ec/LICENSE'
        Invoke-WebRequest -UseBasicParsing -Uri $licenseUri -OutFile (Join-Path $WhisperDirectory 'LICENSE-whisper.cpp')
    }

    & $dotnet.Source publish $project -c Release -r $Runtime --self-contained true -o $stage
    if ($LASTEXITCODE -ne 0) { throw "dotnet publish failed with exit code $LASTEXITCODE." }
    if (-not (Test-Path -LiteralPath (Join-Path $stage 'OpenCaption.exe') -PathType Leaf)) {
        throw 'The Windows executable was not produced.'
    }
    if (-not (Test-Path -LiteralPath (Join-Path $stage 'onnxruntime.dll') -PathType Leaf)) {
        throw 'The native ONNX translation runtime was not published.'
    }

    foreach ($dependency in @('Microsoft.ML.Tokenizers.dll', 'translation-languages.json')) {
        if (-not (Test-Path -LiteralPath (Join-Path $stage $dependency))) {
            throw "Missing offline translation dependency: $dependency"
        }
    }

    $recognitionProject = Join-Path $root 'recognition\OpenCaption.Recognition.csproj'
    $recognitionOutput = Join-Path $stage 'Recognition'
    & $dotnet.Source publish $recognitionProject -c Release -r $Runtime --self-contained true -o $recognitionOutput
    if ($LASTEXITCODE -ne 0) { throw "ReazonSpeech helper publish failed with exit code $LASTEXITCODE." }

    $translation = Join-Path $stage 'translation'
    [void](New-Item -ItemType Directory -Path $translation)
    $tokenizerSource = 'https://huggingface.co/facebook/m2m100_418M/resolve/55c2e61bbf05dfb8d7abccdc3fae6fc8512fd636'
    $tokenizerFiles = @{
        'sentencepiece.bpe.model' = 'd8f7c76ed2a5e0822be39f0a4f95a55eb19c78f4593ce609e2edbc2aea4d380a'
        'vocab.json' = 'b6e77e474aeea8f441363aca7614317c06381f3eacfe10fb9856d5081d1074cc'
    }
    foreach ($name in $tokenizerFiles.Keys) {
        $file = Join-Path $translation $name
        Invoke-WebRequest -UseBasicParsing -Uri "$tokenizerSource/$name" -OutFile $file
        if ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $tokenizerFiles[$name]) {
            throw "M2M100 tokenizer checksum does not match: $name"
        }
    }
    $licenseSource = 'https://huggingface.co/kein5/m2m100_418M-onnx-int8/resolve/edfdb3e670e257cee60858861031fe40e2e17934/LICENSE'
    Invoke-WebRequest -UseBasicParsing -Uri $licenseSource -OutFile (Join-Path $translation 'LICENSE-M2M100')

    $whisper = Join-Path $stage 'whisper'
    [void](New-Item -ItemType Directory -Path $whisper)
    Copy-Item -LiteralPath (Join-Path $WhisperDirectory 'whisper-cli.exe') -Destination $whisper
    Get-ChildItem -LiteralPath $WhisperDirectory -File |
        Where-Object { $_.Extension -eq '.dll' -or $_.Name -like 'LICENSE*' } |
        Copy-Item -Destination $whisper

    if ($Installer) {
        $redist = Join-Path $downloads "vc_redist.$architecture.exe"
        Invoke-WebRequest -UseBasicParsing -Uri "https://aka.ms/vc14/vc_redist.$architecture.exe" -OutFile $redist
        $signature = Get-AuthenticodeSignature -LiteralPath $redist
        if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.GetNameInfo('SimpleName', $false) -ne 'Microsoft Corporation') {
            throw "Microsoft Visual C++ Redistributable signature verification failed: $redist"
        }
        $allowedArchitecture = if ($architecture -eq 'arm64') { 'arm64' } else { 'x64compatible' }
        $definition = Join-Path $root 'windows\OpenCaption.iss'
        & $InnoCompiler "/DAppSource=$stage" "/DArchitecture=$allowedArchitecture" "/DRedistArchitecture=$architecture" "/DRedistSource=$redist" "/O$output" "/FOpenCaption-Setup-$Runtime" $definition
        if ($LASTEXITCODE -ne 0) { throw "Inno Setup failed with exit code $LASTEXITCODE." }
        Write-Host "Installer: $(Join-Path $output "OpenCaption-Setup-$Runtime.exe")"
    }

    if (Test-Path -LiteralPath $publish) { Remove-Item -LiteralPath $publish -Recurse -Force }
    Move-Item -LiteralPath $stage -Destination $publish
    Write-Host "Application: $(Join-Path $publish 'OpenCaption.exe')"
}
finally {
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
    if (Test-Path -LiteralPath $downloads) { Remove-Item -LiteralPath $downloads -Recurse -Force }
}
