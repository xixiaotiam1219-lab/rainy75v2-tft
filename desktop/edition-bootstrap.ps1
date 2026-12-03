# SPDX-License-Identifier: MIT
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$nodeVersion = 'v24.11.0'
$nodeFileSha256 = 'B7D912484D42E7A0D0CB5B26A86410EC973A79ECE7D61AD535E2D1A97A9026E1'
$nodeZipSha256 = '1054540BCE22B54EC7E50EBC078EC5D090700A77657607A58F6A64DF21F49FDD'
$distribution = "node-${nodeVersion}-win-x64"
$package = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$runtimeDir = Join-Path $env:LOCALAPPDATA "Rainy75V2-TFT\runtime\$distribution"
$runtime = Join-Path $runtimeDir 'node.exe'

function Test-FileSha256([string] $File, [string] $Hash) {
    return (Test-Path -LiteralPath $File -PathType Leaf) -and
        (Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash -eq $Hash
}

function Initialize-SharedNode {
    # Each package and foreground process uses the same version-specific cache.
    $lock = [Threading.Mutex]::new($false, "Local\Rainy75V2-TFT-$distribution")
    $acquired = $false
    $download = $null
    $candidate = $null
    try {
        try {
            $acquired = $lock.WaitOne([TimeSpan]::FromMinutes(5))
        } catch [Threading.AbandonedMutexException] {
            $acquired = $true
        }
        if (!$acquired) { throw 'Another installer is still preparing the shared runtime.' }
        if (Test-FileSha256 $runtime $nodeFileSha256) { return }

        [IO.Directory]::CreateDirectory($runtimeDir) | Out-Null
        $suffix = [Guid]::NewGuid().ToString('N')
        $candidate = Join-Path $runtimeDir "node-$suffix.tmp"
        $provided = Join-Path $package "$distribution.zip"
        $nodeOnPath = Get-Command node.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if (!(Test-Path -LiteralPath $provided -PathType Leaf) -and
            $nodeOnPath -and (Test-FileSha256 $nodeOnPath.Source $nodeFileSha256)) {
            Copy-Item -LiteralPath $nodeOnPath.Source -Destination $candidate
        } else {
            $archive = $provided
            if (!(Test-Path -LiteralPath $archive -PathType Leaf)) {
                $download = Join-Path $runtimeDir "node-$suffix.zip"
                Write-Host "Downloading the shared Node.js runtime ($nodeVersion, Windows x64). This is done once."
                [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
                Invoke-WebRequest -UseBasicParsing -Uri "https://nodejs.org/dist/$nodeVersion/$distribution.zip" -OutFile $download -TimeoutSec 180
                $archive = $download
            }
            if (!(Test-FileSha256 $archive $nodeZipSha256)) {
                throw 'Node.js ZIP checksum mismatch.'
            }
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $zip = [IO.Compression.ZipFile]::OpenRead($archive)
            try {
                $entry = $zip.GetEntry("$distribution/node.exe")
                if (!$entry -or $entry.Length -ne 89872896) { throw 'Node.js ZIP has an unexpected layout.' }
                [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $candidate)
            } finally {
                $zip.Dispose()
            }
        }
        if (!(Test-FileSha256 $candidate $nodeFileSha256)) {
            throw 'Node.js executable checksum mismatch.'
        }
        if (Test-Path -LiteralPath $runtime -PathType Leaf) {
            [IO.File]::Replace($candidate, $runtime, [NullString]::Value)
        } else {
            [IO.File]::Move($candidate, $runtime)
        }
    } finally {
        foreach ($temp in @($candidate, $download)) {
            if ($temp -and (Test-Path -LiteralPath $temp -PathType Leaf)) {
                Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue
            }
        }
        if ($acquired) { $lock.ReleaseMutex() }
        $lock.Dispose()
    }
}

try {
    if (!$env:LOCALAPPDATA) { throw 'The Windows Local AppData folder is unavailable.' }
    $server = Join-Path $PSScriptRoot 'gui-server.cjs'
    $html = Join-Path $package 'install.html'
    if (!(Test-Path -LiteralPath $server -PathType Leaf) -or !(Test-Path -LiteralPath $html -PathType Leaf)) {
        throw 'Extract the entire ZIP before opening the installer.'
    }
    Initialize-SharedNode
    $env:RAINY75_DATA = Join-Path $package 'app\data'
    $env:RAINY75_FONT = Join-Path $package 'app\FONT.BIN'
    Write-Host 'Opening the installer. Keep this window open until setup is complete.'
    & $runtime $server --html $html --open
    exit $LASTEXITCODE
} catch {
    Write-Host $_.Exception.Message
    Write-Host "If needed, download $distribution.zip from nodejs.org and put it next to install.html."
    exit 1
}
