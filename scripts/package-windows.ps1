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
[void](New-Item -ItemType Directory -Path $stage -Force)

try {
    & $dotnet.Source publish $project -c Release -r $Runtime --self-contained true -o $stage
    if ($LASTEXITCODE -ne 0) { throw "dotnet publish failed with exit code $LASTEXITCODE." }
    if (-not (Test-Path -LiteralPath (Join-Path $stage 'OpenCaption.exe') -PathType Leaf)) {
        throw 'The Windows executable was not produced.'
    }

    if ($WhisperDirectory) {
        $whisper = Join-Path $stage 'whisper'
        [void](New-Item -ItemType Directory -Path $whisper)
        Copy-Item -LiteralPath (Join-Path $WhisperDirectory 'whisper-cli.exe') -Destination $whisper
        Get-ChildItem -LiteralPath $WhisperDirectory -File |
            Where-Object { $_.Extension -eq '.dll' -or $_.Name -like 'LICENSE*' } |
            Copy-Item -Destination $whisper
    }

    if ($Installer) {
        $architecture = if ($Runtime -eq 'win-arm64') { 'arm64' } else { 'x64compatible' }
        $definition = Join-Path $root 'windows\OpenCaption.iss'
        & $InnoCompiler "/DAppSource=$stage" "/DArchitecture=$architecture" "/O$output" "/FOpenCaption-Setup-$Runtime" $definition
        if ($LASTEXITCODE -ne 0) { throw "Inno Setup failed with exit code $LASTEXITCODE." }
        Write-Host "Installer: $(Join-Path $output "OpenCaption-Setup-$Runtime.exe")"
    }

    if (Test-Path -LiteralPath $publish) { Remove-Item -LiteralPath $publish -Recurse -Force }
    Move-Item -LiteralPath $stage -Destination $publish
    Write-Host "Application: $(Join-Path $publish 'OpenCaption.exe')"
}
finally {
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
}
