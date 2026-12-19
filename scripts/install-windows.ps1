[CmdletBinding()]
param(
    [ValidateSet('win-x64', 'win-arm64')]
    [string]$Runtime = 'win-x64',
    [string]$WhisperDirectory,
    [string]$InnoCompiler,
    [switch]$Installer
)

$ErrorActionPreference = 'Stop'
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
$startMenu = [Environment]::GetFolderPath('Programs', 'Create')
$shortcutPath = Join-Path $startMenu 'OpenCaption.lnk'
$shell = New-Object -ComObject WScript.Shell
$shortcut = $shell.CreateShortcut($shortcutPath)
$shortcut.TargetPath = $application
$shortcut.WorkingDirectory = $applicationDirectory
$shortcut.Save()
Write-Host "Start menu shortcut: $shortcutPath"

Start-Process -FilePath $application -WorkingDirectory $applicationDirectory
