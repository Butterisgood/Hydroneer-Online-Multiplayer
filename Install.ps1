param(
    [string]$GameRoot = (Split-Path $PSScriptRoot -Parent),
    [string]$Archive = (Join-Path $env:TEMP 'Hydroneer-UE4SS_v3.0.1.zip')
)
$ErrorActionPreference = 'Stop'
if (!$PSBoundParameters.ContainsKey('GameRoot') -and
    !(Test-Path -LiteralPath (Join-Path $GameRoot 'Mining\Binaries\Win64\Mining-Win64-Shipping.exe') -PathType Leaf)) {
    $detector = Join-Path $PSScriptRoot 'installer\Setup.ps1'
    if (Test-Path -LiteralPath $detector -PathType Leaf) {
        $detected = & $detector -DetectOnly
        if ($detected) { $GameRoot = $detected }
    }
}
$bin = Join-Path $GameRoot 'Mining\Binaries\Win64'
if (!(Test-Path -LiteralPath (Join-Path $bin 'Mining-Win64-Shipping.exe') -PathType Leaf)) {
    throw "Hydroneer executable missing in $bin"
}
$sources = Join-Path $PSScriptRoot 'HydroMultiplayer\Scripts'
$adapters = 'VoxelPatchBatch.dll', 'MenuSession.dll'
foreach ($name in (@('main.lua') + $adapters)) {
    if (!(Test-Path -LiteralPath (Join-Path $sources $name) -PathType Leaf)) {
        throw "The extracted mod is missing $name. Extract the entire package and try again."
    }
}

# Accept an existing pinned loader without obtaining its archive a second time.
$binaries = @{
    'dwmapi.dll' = 'CE596412BEFA68C30B7F88F65BEB77D9BDAD55E9B96A276A5A9CF690C63F24BB'
    'UE4SS.dll' = '8AC18FBFFC1EF96B0662D4A2D537B3F224C26D65CAABA7989A9404C566102B26'
}
$missing = @(foreach ($name in $binaries.Keys) {
    $dest = Join-Path $bin $name
    if (!(Test-Path -LiteralPath $dest -PathType Leaf)) { $name }
    elseif ((Get-FileHash -LiteralPath $dest).Hash -ne $binaries[$name]) {
        throw "A different loader is already installed at $dest. This build uses UE4SS 3.0.1. Restore or switch loaders before trying again."
    }
})
$settings = Join-Path $bin 'UE4SS-settings.ini'
if (!(Test-Path -LiteralPath $settings -PathType Leaf)) {
    $missing += 'UE4SS-settings.ini'
} elseif (Select-String -LiteralPath $settings -Pattern '^\s*ModsFolderPath\s*=\s*[^;\s]' -Quiet) {
    throw "Your existing UE4SS settings redirect the Mods folder. This build expects Mods under $bin. Check ModsFolderPath in $settings."
}

$bundledLoader = Join-Path $PSScriptRoot 'Loader'
if ($missing.Count -and (Test-Path -LiteralPath $bundledLoader -PathType Container)) {
    foreach ($name in $missing) {
        $source = Join-Path $bundledLoader $name
        if (!(Test-Path -LiteralPath $source -PathType Leaf)) { throw "The bundled loader is missing $name." }
        if ($binaries.ContainsKey($name) -and (Get-FileHash -LiteralPath $source).Hash -ne $binaries[$name]) {
            throw "The bundled loader failed verification: $name"
        }
    }
    foreach ($name in $missing) { [IO.File]::Copy((Join-Path $bundledLoader $name),(Join-Path $bin $name),$false) }
} elseif ($missing.Count) {
    $archiveHash = '4B47D4BCEDDD2F561A4E395BFA00924CCFC945AF576A2D0C613E6537846C57EC'
    $stage = New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString()))
    try {
        if (!(Test-Path -LiteralPath $Archive -PathType Leaf)) {
            $url = 'https://github.com/UE4SS-RE/RE-UE4SS/releases/download/v3.0.1/UE4SS_v3.0.1.zip'
            Write-Host 'Downloading UE4SS 3.0.1 from its official release...'
            $Archive = Join-Path $stage.FullName 'UE4SS.zip'
            Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $Archive
        }
        if ((Get-FileHash -LiteralPath $Archive).Hash -ne $archiveHash) {
            throw "UE4SS archive failed its SHA-256 check: $Archive"
        }
        # Only install the required files. Other mods from the upstream archive
        # and the user's existing mod list are independent of this playtest.
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $package = [IO.Compression.ZipFile]::OpenRead($Archive)
        try {
            foreach ($name in $missing) {
                $entry = $package.GetEntry($name)
                [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, (Join-Path $bin $name), $false)
            }
        } finally { $package.Dispose() }
    } finally {
        $tmp = [IO.Path]::GetTempPath().TrimEnd('\')
        $target = (Resolve-Path -LiteralPath $stage.FullName).Path
        if ((Split-Path $target -Parent) -eq $tmp -and (Split-Path $target -Leaf) -match '^[0-9a-f-]{36}$') {
            Remove-Item -LiteralPath $target -Recurse -Force
        }
    }
}
$mod = Join-Path $bin 'Mods\HydroMultiplayer'
$scripts = New-Item -ItemType Directory -Force -Path (Join-Path $mod 'Scripts')
$payload = @(Get-ChildItem -LiteralPath $sources -File -Filter '*.lua')
$payload += foreach ($name in $adapters) { Get-Item -LiteralPath (Join-Path $sources $name) }
foreach ($file in $payload) {
    $target = Join-Path $scripts.FullName $file.Name
    if (!(Test-Path -LiteralPath $target) -or (Get-FileHash -LiteralPath $target).Hash -ne (Get-FileHash -LiteralPath $file.FullName).Hash) {
        Copy-Item -LiteralPath $file.FullName -Destination $target -Force
    }
}
$enabled = Join-Path $mod 'enabled.txt'
if (!(Test-Path -LiteralPath $enabled -PathType Leaf)) { [IO.File]::WriteAllText($enabled, '') }
Write-Output "Installed HydroMultiplayer in $mod"
