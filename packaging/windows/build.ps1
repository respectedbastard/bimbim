param(
    [ValidatePattern('^\d+\.\d+\.\d+$')]
    [string] $Version = '0.1.0',
    [string] $ProtocInclude,
    [switch] $Test
)

$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT' -or [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'X64') {
    throw 'Build on Windows x64 with Flutter and Visual Studio Desktop development with C++.'
}

$root = Resolve-Path (Join-Path $PSScriptRoot '../..')
$proto = Join-Path $root 'proto'
$protoc = (Get-Command protoc -CommandType Application).Source
if (!$ProtocInclude) {
    $ProtocInclude = Join-Path (Split-Path (Split-Path $protoc)) 'include'
}
$ProtocInclude = (Resolve-Path $ProtocInclude).Path
$timestamp = Join-Path $ProtocInclude 'google/protobuf/timestamp.proto'
if (!(Test-Path -LiteralPath $timestamp)) {
    throw 'Set -ProtocInclude to the protobuf include directory containing google/protobuf/timestamp.proto.'
}

function Invoke-Native([string] $Program, [string[]] $Arguments) {
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Program exited with code $LASTEXITCODE" }
}

$out = Join-Path $PSScriptRoot 'out'
New-Item -ItemType Directory -Force -Path $out | Out-Null
$stage = Join-Path $out ('.staging-' + [guid]::NewGuid().ToString('N'))
$payload = Join-Path $stage 'payload'
New-Item -ItemType Directory -Path $payload -Force | Out-Null
try {
    $xrayRelease = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../xray-release.txt') |
        Where-Object { $_ -match '^windows-x64 ' }
    if (!$xrayRelease) { throw 'Windows x64 Xray Core release is missing.' }
    $xrayUrl, $xrayHash = ($xrayRelease -split '\s+')[1, 2]
    $xrayArchive = Join-Path $stage 'xray.zip'
    $xrayFiles = Join-Path $stage 'xray'
    if ($env:XRAY_ARCHIVE) {
        Copy-Item -LiteralPath $env:XRAY_ARCHIVE -Destination $xrayArchive
    } else {
        Invoke-WebRequest -UseBasicParsing -Uri $xrayUrl -OutFile $xrayArchive
    }
    if ((Get-FileHash -LiteralPath $xrayArchive -Algorithm SHA256).Hash -ne $xrayHash) {
        throw 'The downloaded Xray Core archive has an unexpected checksum.'
    }
    Expand-Archive -LiteralPath $xrayArchive -DestinationPath $xrayFiles
    Copy-Item -LiteralPath (Join-Path $xrayFiles 'xray.exe') -Destination $payload
    Copy-Item -LiteralPath (Join-Path $xrayFiles 'LICENSE') -Destination (Join-Path $payload 'Xray-LICENSE.txt')
    ('Xray Core source code: ' + ($xrayUrl -replace '/download/([^/]+)/[^/]+$', '/tag/$1')) |
        Set-Content -LiteralPath (Join-Path $payload 'Xray-SOURCE.txt')
    Invoke-Native (Join-Path $payload 'xray.exe') @('version')
    Remove-Item -LiteralPath $xrayFiles -Recurse -Force
    Remove-Item -LiteralPath $xrayArchive

    Push-Location (Join-Path $root 'daemon')
    try {
        New-Item -ItemType Directory -Force -Path gen | Out-Null
        Invoke-Native $protoc @('-I', $proto, '-I', $ProtocInclude, '--go_out=gen',
            '--go_opt=module=vpnclient/daemon/gen', '--go-grpc_out=gen',
            '--go-grpc_opt=module=vpnclient/daemon/gen', 'vpn/v1/daemon.proto')
        $singBox = (& go list -m -f '{{.Version}}' github.com/sagernet/sing-box)
        if ($LASTEXITCODE -ne 0) { throw 'Could not determine sing-box version' }
        $singBox = $singBox.TrimStart('v')
        if ($Test) { Invoke-Native go @('test', '-tags', 'with_quic,with_utls', './...') }
        $linker = "-s -w -buildid= -X vpnclient/daemon/internal/version.Daemon=$Version -X github.com/sagernet/sing-box/constant.Version=$singBox"
        Invoke-Native go @('build', '-trimpath', '-tags', 'with_quic,with_utls', '-ldflags', $linker,
            '-o', (Join-Path $payload 'vpnd.exe'), './cmd/vpnd')
        Invoke-Native go @('build', '-trimpath', '-ldflags', '-s -w -buildid=',
            '-o', (Join-Path $payload 'vpnctl.exe'), './cmd/vpnctl')
        Invoke-Native (Join-Path $payload 'vpnd.exe') @('-version')
    } finally { Pop-Location }

    Push-Location (Join-Path $root 'app')
    try {
        New-Item -ItemType Directory -Force -Path lib/gen | Out-Null
        Invoke-Native $protoc @('-I', $proto, '-I', $ProtocInclude, '--dart_out=grpc:lib/gen',
            'vpn/v1/daemon.proto', $timestamp)
        Invoke-Native flutter @('pub', 'get', '--enforce-lockfile')
        Invoke-Native flutter @('gen-l10n')
        if ($Test) { Invoke-Native flutter @('test', '--no-pub') }
        Invoke-Native flutter @('build', 'windows', '--release', '--no-pub', "--build-name=$Version")
        Copy-Item -Path 'build/windows/x64/runner/Release/*' -Destination $payload -Recurse -Force
    } finally { Pop-Location }

    Copy-Item -LiteralPath (Join-Path $root 'LICENSE') -Destination $payload
    $geoData = Join-Path $root 'daemon/internal/configbuilder/geodata'
    Copy-Item -LiteralPath (Join-Path $geoData 'NOTICE') -Destination (Join-Path $payload 'GeoData-NOTICE.txt')
    Copy-Item -LiteralPath (Join-Path $geoData 'LICENSE-V2Fly') -Destination (Join-Path $payload 'GeoData-DomainList-LICENSE.txt')
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'setup.ps1') -Destination $stage
    $archive = Join-Path $out "vpnclient_${Version}_windows_x64.zip"
    Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $archive -Force
    Write-Output "Built $archive"
} finally {
    Remove-Item -LiteralPath $stage -Recurse -Force
}
