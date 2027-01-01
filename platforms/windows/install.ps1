param(
    [string]$BinaryPath = ".\v2v.exe"
)

$InstallDir = Join-Path $env:LOCALAPPDATA "v2v"
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
Copy-Item -Force $BinaryPath (Join-Path $InstallDir "v2v.exe")

$DesktopShortcut = Join-Path ([Environment]::GetFolderPath("Programs")) "v2v.lnk"
$WshShell = New-Object -ComObject WScript.Shell
$Shortcut = $WshShell.CreateShortcut($DesktopShortcut)
$Shortcut.TargetPath = Join-Path $InstallDir "v2v.exe"
$Shortcut.Arguments = "ui"
$Shortcut.WorkingDirectory = $InstallDir
$Shortcut.Save()

Write-Host "Installed v2v to $InstallDir\v2v.exe"
Write-Host "Start Menu shortcut created."
Write-Host "Note: Place sing-box.exe (with wintun.dll) in PATH or $env:USERPROFILE\.config\overlay-vpn\ and run as Administrator for TUN mode."
