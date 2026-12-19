[CmdletBinding()]
param(
    [ValidateSet('win-x64', 'win-arm64')]
    [string]$Runtime = 'win-x64',
    [string]$WhisperDirectory,
    [string]$InnoCompiler,
    [switch]$Installer
)

$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT') { throw 'Run this script on Windows.' }

function Test-DotNet10Sdk {
    $dotnet = Get-Command dotnet -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $dotnet) { return $false }
    $versions = & $dotnet.Source --list-sdks
    return ($LASTEXITCODE -eq 0 -and (@($versions) -match '^10\.').Count -gt 0)
}

function Update-ProcessPath {
    $env:Path = (@(
        [Environment]::GetEnvironmentVariable('Path', 'Machine')
        [Environment]::GetEnvironmentVariable('Path', 'User')
        $originalPath
    ) | Where-Object { $_ }) -join ';'
}

$originalPath = $env:Path
if (-not (Test-DotNet10Sdk)) {
    Update-ProcessPath
    if (-not (Test-DotNet10Sdk)) {
        $winget = Get-Command winget.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $winget) {
            throw 'WinGet is unavailable. Install the .NET 10 SDK for Windows manually and rerun this script.'
        }

        Write-Host 'Installing the .NET 10 SDK...'
        & $winget.Source install --id Microsoft.DotNet.SDK.10 --exact --source winget
        if ($LASTEXITCODE -ne 0) { throw "WinGet failed to install the .NET 10 SDK (exit code $LASTEXITCODE)." }

        Update-ProcessPath
        if (-not (Test-DotNet10Sdk)) {
            throw 'The .NET 10 SDK is still unavailable. Open a new PowerShell window and rerun this script.'
        }
    }
}

$package = @{ Runtime = $Runtime }
if ($WhisperDirectory) { $package.WhisperDirectory = $WhisperDirectory }
if ($InnoCompiler) { $package.InnoCompiler = $InnoCompiler }
if ($Installer -or $InnoCompiler) { $package.Installer = $true }

& (Join-Path $PSScriptRoot 'package-windows.ps1') @package
$root = Split-Path -Parent $PSScriptRoot
if ($package.Installer) {
    $setup = Join-Path $root "dist\windows\OpenCaption-Setup-$Runtime.exe"
    $process = Start-Process -FilePath $setup -Wait -PassThru
    if ($process.ExitCode -ne 0) { throw "The installer exited with code $($process.ExitCode)." }
    return
}

$application = Join-Path $root "dist\windows\$Runtime\OpenCaption.exe"
$applicationDirectory = Split-Path -Parent $application
$shell = New-Object -ComObject WScript.Shell
foreach ($folder in @('Programs', 'DesktopDirectory')) {
    $directory = [Environment]::GetFolderPath($folder, 'Create')
    if (-not $directory) { throw "Could not locate the Windows shortcut folder: $folder" }
    $shortcutPath = Join-Path $directory 'OpenCaption.lnk'
    $shortcut = $shell.CreateShortcut($shortcutPath)
    $shortcut.TargetPath = $application
    $shortcut.IconLocation = "$application,0"
    $shortcut.WorkingDirectory = $applicationDirectory
    $shortcut.Save()
    Write-Host "Shortcut: $shortcutPath"
}

Start-Process -FilePath $application -WorkingDirectory $applicationDirectory
