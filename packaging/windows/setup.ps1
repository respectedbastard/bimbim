#Requires -RunAsAdministrator
param([switch] $Uninstall)

$ErrorActionPreference = 'Stop'
$serviceName = 'VpnClient'
$install = Join-Path ([Environment]::GetFolderPath([Environment+SpecialFolder]::ProgramFiles)) 'VPN Client'
$daemon = Join-Path $install 'vpnd.exe'
$shortcut = Join-Path ([Environment]::GetFolderPath([Environment+SpecialFolder]::CommonPrograms)) 'VPN Client.lnk'
$service = Get-Service -Name $serviceName -ErrorAction SilentlyContinue
if ($service) {
    $registered = Get-CimInstance Win32_Service -Filter "Name='$serviceName'"
    if ($registered.PathName -ne ('"' + $daemon + '"')) {
        throw 'A service with this name exists at a different location.'
    }
}

if ((Test-Path -LiteralPath $install) -and
    ((Get-Item -LiteralPath $install -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
    throw 'The installation directory must not be a reparse point.'
}

if (Get-Process -Name vpnclient -ErrorAction SilentlyContinue) {
    throw 'Quit VPN Client from its tray menu before installing or uninstalling.'
}

if ($Uninstall) {
    if (!$service -and (Test-Path -LiteralPath $install)) {
        throw 'The target directory exists without the VPN Client service.'
    }
    if ($service) {
        Stop-Service -Name $serviceName
        & "$env:SystemRoot/System32/sc.exe" delete $serviceName
        if ($LASTEXITCODE -ne 0) { throw 'Could not remove the Windows service.' }
        $service.Dispose()
    }
    if ([Diagnostics.EventLog]::SourceExists($serviceName)) {
        [Diagnostics.EventLog]::DeleteEventSource($serviceName)
    }
    if (Test-Path -LiteralPath $shortcut) { Remove-Item -LiteralPath $shortcut }
    if (Test-Path -LiteralPath $install) { Remove-Item -LiteralPath $install -Recurse -Force }
    return
}

$payload = Join-Path $PSScriptRoot 'payload'
foreach ($file in @('vpnclient.exe', 'vpnd.exe', 'vpnctl.exe', 'xray.exe', 'flutter_windows.dll', 'data')) {
    if (!(Test-Path -LiteralPath (Join-Path $payload $file))) { throw "Incomplete bundle: $file is missing." }
}
if (!$service -and (Test-Path -LiteralPath $install)) {
    throw 'The target directory already exists without the VPN Client service.'
}

# Stage on the same volume so changing the installed version is a directory rename.
$stage = $install + '.new-' + [guid]::NewGuid().ToString('N')
$backup = $install + '.old-' + [guid]::NewGuid().ToString('N')
$installedNew = $false
$registeredNew = $false
$stoppedForUpdate = $false
$createdEventSource = $false
$hadBackup = $false
$keepBackup = $false

try {
    New-Item -ItemType Directory -Path $stage | Out-Null
    Copy-Item -Path (Join-Path $payload '*') -Destination $stage -Recurse -Force
    if ($service) {
        Stop-Service -Name $serviceName
        $stoppedForUpdate = $true
        Rename-Item -LiteralPath $install -NewName (Split-Path $backup -Leaf)
        $hadBackup = $true
    }
    Rename-Item -LiteralPath $stage -NewName (Split-Path $install -Leaf)
    $installedNew = $true

    if (![Diagnostics.EventLog]::SourceExists($serviceName)) {
        [Diagnostics.EventLog]::CreateEventSource($serviceName, 'Application')
        $createdEventSource = $true
    }
    if (!$service) {
        $serviceOptions = @{
            Name = $serviceName
            BinaryPathName = '"' + $daemon + '"'
            DisplayName = 'VPN Client'
            Description = 'VPN Client tunnel service'
            StartupType = 'Automatic'
        }
        New-Service @serviceOptions | Out-Null
        $registeredNew = $true
    }
    Start-Service -Name $serviceName

    $shell = New-Object -ComObject WScript.Shell
    $link = $shell.CreateShortcut($shortcut)
    $link.TargetPath = Join-Path $install 'vpnclient.exe'
    $link.WorkingDirectory = $install
    $link.Save()
} catch {
    $keepBackup = $true
    if ($installedNew) {
        Stop-Service -Name $serviceName -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $install -Recurse -Force
    }
    if ($registeredNew) {
        & "$env:SystemRoot/System32/sc.exe" delete $serviceName | Out-Null
    }
    if ($createdEventSource) {
        [Diagnostics.EventLog]::DeleteEventSource($serviceName)
    }
    if ($hadBackup) {
        Rename-Item -LiteralPath $backup -NewName (Split-Path $install -Leaf)
    }
    if ($stoppedForUpdate) { Start-Service -Name $serviceName }
    throw
} finally {
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
    if (!$keepBackup -and (Test-Path -LiteralPath $backup)) {
        Remove-Item -LiteralPath $backup -Recurse -Force
    }
}

Write-Output 'Installed VPN Client. Open it from the Start menu as your normal user.'
