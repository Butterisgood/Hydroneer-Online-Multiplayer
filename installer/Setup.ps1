param([string]$GameRoot, [switch]$DetectOnly, [string]$SteamRoot, [switch]$GameOnly, [switch]$UserOnly)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
$stateDir = Join-Path $env:LOCALAPPDATA 'HydroMultiplayer'
$configFile = Join-Path $stateDir 'FriendGameRoot.txt'
function Test-Game([string]$folder) {
    if ([string]::IsNullOrWhiteSpace($folder)) { return $false }
    try { return [IO.File]::Exists([IO.Path]::Combine($folder, 'Mining\Binaries\Win64\Mining-Win64-Shipping.exe')) }
    catch { return $false }
}
function Find-Game {
    if (!$SteamRoot -and [IO.File]::Exists($configFile)) {
        $saved=[IO.File]::ReadAllText($configFile).Trim()
        if (Test-Game $saved) { return $saved }
    }
    $roots = if ($SteamRoot) { @($SteamRoot) } else {
        @((Get-ItemProperty 'HKCU:\Software\Valve\Steam' -Name SteamPath -ErrorAction SilentlyContinue).SteamPath,
          (Get-ItemProperty 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam' -Name InstallPath -ErrorAction SilentlyContinue).InstallPath,
          (Join-Path ${env:ProgramFiles(x86)} 'Steam'))
    }
    foreach ($root in @($roots | Where-Object {$_} | Select-Object -Unique)) {
        $libs = @($root)
        if (![IO.Directory]::Exists($root)) { continue }
        $vdf = [IO.Path]::Combine($root, 'steamapps\libraryfolders.vdf')
        if ([IO.File]::Exists($vdf)) {
            foreach ($line in [IO.File]::ReadLines($vdf)) {
                if ($line -match '^\s*"(?:path|\d+)"\s*"([^"]+)"' -and [IO.Path]::IsPathRooted($Matches[1])) {
                    $libs += $Matches[1].Replace('\\','\')
                }
            }
        }
        foreach ($lib in ($libs | Select-Object -Unique)) {
            if (![IO.Directory]::Exists($lib)) { continue }
            $apps=[IO.Path]::Combine($lib,'steamapps')
            $name='Hydroneer'
            $acf=[IO.Path]::Combine($apps,'appmanifest_1106840.acf')
            if ([IO.File]::Exists($acf) -and [IO.File]::ReadAllText($acf) -match '(?im)^\s*"installdir"\s*"([^"\\/]+)"') {
                $name=$Matches[1]
            }
            $path=[IO.Path]::Combine($apps,'common',$name)
            if (Test-Game $path) { return [IO.Path]::GetFullPath($path) }
        }
    }
}
if ($DetectOnly) { Find-Game; return }
if (!$GameRoot) {
    $detected=Find-Game
    if ($detected) {
        Write-Host "Steam game folder: $detected"
        $GameRoot=Read-Host 'Press Enter to use this folder or paste another path'
        if (!$GameRoot) { $GameRoot=$detected }
    } else { $GameRoot=Read-Host 'Paste the Hydroneer folder from Steam > Manage > Browse local files' }
}
$GameRoot=$GameRoot.Trim().Trim('"')
if (!(Test-Game $GameRoot)) { throw "Choose the Hydroneer game folder containing Mining\Binaries\Win64. Checked: $GameRoot" }
$GameRoot=(Resolve-Path -LiteralPath $GameRoot).ProviderPath
$packageRoot=$PSScriptRoot
if (![IO.File]::Exists((Join-Path $packageRoot 'Install.ps1'))) { $packageRoot=Split-Path $PSScriptRoot -Parent }
$installer=Join-Path $packageRoot 'Install.ps1'
$exe=Join-Path $GameRoot 'Mining\Binaries\Win64\Mining-Win64-Shipping.exe'
foreach ($process in (Get-Process -Name 'Mining-Win64-Shipping' -ErrorAction SilentlyContinue)) {
    if ($process.Path -eq $exe) { throw 'Close Hydroneer in Steam, then run the installer again.' }
}

function Install-GameFiles {
    try { & $installer -GameRoot $GameRoot }
    catch {
        $cause=$_.Exception
        while ($cause) {
            if (($cause -is [UnauthorizedAccessException]) -or (($cause.HResult -band 65535) -eq 5)) {
                [Console]::Error.WriteLine('Windows needs permission to update this Steam library.')
                exit 5
            }
            $cause=$cause.InnerException
        }
        throw
    }
}
if ($GameOnly) { Install-GameFiles; return }

function Copy-Changed([string]$source,[string]$dest) {
    if ([IO.File]::Exists($dest) -and (Get-FileHash -LiteralPath $source).Hash -eq (Get-FileHash -LiteralPath $dest).Hash) { return }
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dest)) | Out-Null
    [IO.File]::Copy($source,$dest,$true)
}
$backendNames = 'StartFriend.cmd','ChooseFriend.ps1','FriendSession.py','DirectPeer.py','LivePair.py','ItemWire.py','WorldTransfer.py','SteamPackets.py','SteamBridge.py'
$backend=@{}
foreach ($name in $backendNames) {
    $path=Join-Path $packageRoot $name
    if (![IO.File]::Exists($path)) { $path=Join-Path $packageRoot "network\$name" }
    if (![IO.File]::Exists($path)) { throw "Missing multiplayer component: $name" }
    $backend[$name]=$path
}
[IO.Directory]::CreateDirectory($stateDir) | Out-Null
$lock=$null
try {
    try { $lock=[IO.File]::Open((Join-Path $stateDir 'FriendInstall.lock'),'OpenOrCreate','ReadWrite','None') }
    catch [IO.IOException] { throw 'Another installation is in progress. Please try again after it finishes.' }
    $runtime=Join-Path $packageRoot 'FriendRuntime'
    $installedRuntime=Join-Path $stateDir 'FriendRuntime'
    if ([IO.File]::Exists((Join-Path $runtime 'python.exe'))) {
        foreach ($dir in 'FriendRuntime','Notices') {
            $src=Join-Path $packageRoot $dir
            foreach ($file in [IO.Directory]::EnumerateFiles($src,'*','AllDirectories')) {
                Copy-Changed $file (Join-Path $stateDir $file.Substring($packageRoot.Length+1))
            }
        }
        $python=Join-Path $installedRuntime 'python.exe'
    } elseif ([IO.File]::Exists((Join-Path $installedRuntime 'python.exe'))) {
        $python=Join-Path $installedRuntime 'python.exe'
    } elseif ([IO.File]::Exists((Join-Path $stateDir 'PeerEnv\Scripts\python.exe'))) {
        $python=Join-Path $stateDir 'PeerEnv\Scripts\python.exe'
    } else { throw 'Run Hydroneer-Multiplayer-Setup.exe to install the included private runtime.' }
    $installedBackend=Join-Path $stateDir 'FriendBackend'
    foreach ($name in $backendNames) { Copy-Changed $backend[$name] (Join-Path $installedBackend $name) }
    Push-Location -LiteralPath $installedBackend
    try {
        & $python -B -c 'import aioquic.asyncio, cryptography.x509, FriendSession, DirectPeer, WorldTransfer'
        if ($LASTEXITCODE -ne 0) { throw 'The included networking runtime failed verification. Run the installer again.' }
    } finally { Pop-Location }
    if (!$UserOnly) { Install-GameFiles }
    [IO.File]::WriteAllText($configFile,$GameRoot)
    $guide=Join-Path $PSScriptRoot 'START-HERE.txt'
    if ([IO.File]::Exists($guide)) { Copy-Changed $guide (Join-Path $stateDir 'START-HERE.txt') }
    Write-Host 'Open Hydroneer in Steam, then choose Multiplayer on the title screen.'
} finally {
    if ($lock) { $lock.Dispose() }
}
