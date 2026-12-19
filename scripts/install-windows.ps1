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
