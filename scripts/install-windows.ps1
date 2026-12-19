[CmdletBinding()]
param(
    [ValidateSet('win-x64', 'win-arm64')]
    [string]$Runtime = 'win-x64',
    [string]$WhisperDirectory,
    [string]$InnoCompiler
)

$ErrorActionPreference = 'Stop'
$package = @{ Runtime = $Runtime; Installer = $true }
if ($WhisperDirectory) { $package.WhisperDirectory = $WhisperDirectory }
if ($InnoCompiler) { $package.InnoCompiler = $InnoCompiler }

& (Join-Path $PSScriptRoot 'package-windows.ps1') @package
$root = Split-Path -Parent $PSScriptRoot
$installer = Join-Path $root "dist\windows\OpenCaption-Setup-$Runtime.exe"
$process = Start-Process -FilePath $installer -Wait -PassThru
if ($process.ExitCode -ne 0) { throw "The installer exited with code $($process.ExitCode)." }
