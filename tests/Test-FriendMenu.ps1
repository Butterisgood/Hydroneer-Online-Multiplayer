[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Level,
    [string]$Slot='ImportedWorldFresh',
    [switch]$ExpectCacheHit,
    [switch]$CheckAnimations,
    [switch]$CheckFishing,
    [switch]$CheckWorldStations,
    [switch]$CheckParty,
    [switch]$CheckCartCargo,
    [switch]$CheckVehicleTerrain,
    [switch]$CheckVehicleSync,
    [switch]$SteamLoopback,
    [ValidateSet('lan','radmin')][string]$DirectTransport,
    [ValidateRange(0,2)][int]$ExtraSteamGuests
)
$ErrorActionPreference='Stop'
if ($SteamLoopback -and $DirectTransport) {throw 'Choose either Steam or a direct adapter for this run.'}
if ($SteamLoopback -and $CheckParty) {throw 'Use ExtraSteamGuests for the local Steam party test.'}
if ($ExtraSteamGuests -and !$SteamLoopback) {throw 'ExtraSteamGuests requires SteamLoopback.'}
if ($SteamLoopback -and $ExpectCacheHit) {throw 'The local Steam test uses a fresh disposable save cache.'}
if ($Slot -notmatch '^[\w -]{1,60}$') {throw 'Give the isolated test slot a simple display name.'}
$source=Get-Item -LiteralPath $Level
if ($source.Name -ne 'Level.sav') {throw 'Select the Level.sav to use for testing.'}
$launcher=Join-Path $PSScriptRoot 'Client.ps1'
$clients=Join-Path $env:LOCALAPPDATA 'HydroMultiplayer\Clients'
$seed=Join-Path ([IO.Path]::GetTempPath()) ('HydroFriendMenu-'+[Guid]::NewGuid().ToString('N'))
$games=@()
$testFlag=$env:HYDRONEER_MENU_TEST
$steamFlag=$env:HYDRONEER_STEAM_LOOPBACK_TEST
$steamSeat=$env:HYDRONEER_STEAM_LOCAL_GUEST
$directFlag=$env:HYDRONEER_MENU_TEST_DIRECT
function Start-MenuGame([string]$seedProfile) {
    $argsForGame=@{StartClient=$true}
    if ($seedProfile) { $argsForGame.SeedProfile=$seedProfile }
    $line=& $launcher @argsForGame
    if ($line -notmatch '(\d+)$') {throw "Could not identify the client: $line"}
    $id=[int]$Matches[1]
    $process=Get-Process -Id $id
    $identity="$id $($process.StartTime.ToFileTimeUtc())"
    $dir=Get-ChildItem -LiteralPath $clients -Directory | Sort-Object CreationTime -Descending |
        Where-Object {$record=Join-Path $_.FullName 'process.txt'; (Test-Path -LiteralPath $record) -and [IO.File]::ReadAllText($record) -eq $identity} | Select-Object -First 1
    if (!$dir) {throw 'Could not find the isolated launch profile.'}
    Write-Host "Test game $id in $($dir.Name)"
    [pscustomobject]@{Process=$process; Dir=$dir.FullName}
}
function Read-Result($game,[string]$name) {
    $path=Join-Path $game.Dir $name
    if (Test-Path -LiteralPath $path) {try {return [IO.File]::ReadAllText($path)} catch [IO.IOException] {}}
    return ''
}
function Wait-Result($game,[string]$name,[string]$prefix) {
    $deadline=[DateTime]::UtcNow.AddSeconds(150)
    while ([DateTime]::UtcNow -lt $deadline) {
        if ($game.Process.HasExited) {throw "Game $($game.Process.Id) exited while waiting for $name."}
        $status=Read-Result $game 'friend-status.txt'
        if ($status -match '^(ERROR|CANCELLED)') {throw $status}
        $err=Read-Result $game 'friend-menu-error.txt'
        if ($err) {throw $err}
        $value=Read-Result $game $name
        if ($value.StartsWith($prefix,[StringComparison]::Ordinal)) {return}
        Start-Sleep -Milliseconds 350
    }
    throw "Timed out waiting for $name. $status Travel: $(Read-Result $game 'friend-travel.txt')"
}
try {
    $env:HYDRONEER_MENU_TEST='1'
    $env:HYDRONEER_STEAM_LOOPBACK_TEST=if ($SteamLoopback) {'1'} else {'0'}
    $env:HYDRONEER_STEAM_LOCAL_GUEST='1'
    $env:HYDRONEER_MENU_TEST_DIRECT=if ($DirectTransport) {$DirectTransport.ToLowerInvariant()} else {$null}
    $seedSlot=New-Item -ItemType Directory -Path (Join-Path $seed "Saved\SaveGames\$Slot") -Force
    Copy-Item -LiteralPath $source.FullName -Destination $seedSlot.FullName
    $hostGame=Start-MenuGame $seed
    $games+=$hostGame
    [IO.File]::WriteAllText((Join-Path $hostGame.Dir 'menu-test.request'),"host $Slot")
    Wait-Result $hostGame 'friend-status.txt' 'WAITING '
    if ($SteamLoopback -and -not (Read-Result $hostGame 'friend-share.txt').StartsWith('HYST3-')) {
        throw 'The host did not create a Steam invite.'
    }
    if ($env:HYDRONEER_SHARE_UI_TEST -eq '1') {
        $expectedShare=if ($SteamLoopback) {'ready'} else {'private'}
        Wait-Result $hostGame 'invite-panel-test.txt' $expectedShare
    }
    if ((Read-Result $hostGame 'load-status.txt') -cne "Ready $Slot") {throw 'The host loaded an unexpected slot.'}
    Write-Host "Native Host and Play loaded $Slot."
    # Create a shovel after the host's starting save is fixed and before the guest joins.
    $before = Read-Result $hostGame 'friend-initial-items.out'
    if (!$before) {throw 'Initial item snapshot was not captured.'}
    $beforeShovels = [regex]::Matches($before, ';\d+ BP_ShovelT1_C ').Count
    [IO.File]::WriteAllText((Join-Path $hostGame.Dir 'item-test.request'),'spawn')
    $guest=Start-MenuGame
    $games+=$guest
    Copy-Item -LiteralPath (Join-Path $hostGame.Dir 'friend-share.txt') -Destination (Join-Path $guest.Dir 'test-join.txt')
    [IO.File]::WriteAllText((Join-Path $guest.Dir 'menu-test.request'),'join')
    Wait-Result $guest 'friend-status.txt' 'CONNECTED '
    Wait-Result $hostGame 'friend-status.txt' 'CONNECTED '
    & python (Join-Path $PSScriptRoot 'PairWindows.py') $hostGame.Process.Id $guest.Process.Id
    if ($LASTEXITCODE) { Write-Warning 'Could not arrange the two game windows.' }
    $oldHostPose=Read-Result $hostGame 'applied.txt'
    $oldGuestPose=Read-Result $guest 'applied.txt'
    Start-Sleep -Seconds 12
    foreach ($g in $games) {
        if ($g.Process.HasExited) {throw "Game $($g.Process.Id) exited after connecting."}
    }
    $hostPose=Read-Result $hostGame 'applied.txt'
    $guestPose=Read-Result $guest 'applied.txt'
    if (!$hostPose -or !$guestPose -or $hostPose -eq $oldHostPose -or $guestPose -eq $oldGuestPose) {
        throw 'Both clients must continue to apply remote player updates.'
    }
    $hostState = Read-Result $hostGame 'item-state.txt'
    $guestState = Read-Result $guest 'item-state.txt'
    $hostShovels = [regex]::Matches($hostState, '(?m)^\d+ BP_ShovelT1_C ').Count
    $guestShovels = [regex]::Matches($guestState, '(?m)^\d+ BP_ShovelT1_C ').Count
    if ($guestShovels -ne $hostShovels -or $hostShovels -le $beforeShovels) {
        throw "The shovel created before joining did not replicate ($beforeShovels initially, $hostShovels host, $guestShovels guest)."
    }
    if ($SteamLoopback) {
        $hostSteam=Read-Result $hostGame 'steam-handshake.log'
        $guestSteam=Read-Result $guest 'steam-handshake.log'
        if ($hostSteam -notmatch 'Guest hello authenticated' -or $guestSteam -notmatch 'Steam handshake complete') {
            throw 'The game joined without confirming the expected Steam packet handshake.'
        }
        Write-Host 'Both games confirmed the Steamworks packet handshake.'
    }
    $transfer=Read-Result $guest 'friend-download.json' | ConvertFrom-Json
    if ($SteamLoopback -and ($transfer.network_bytes -lt $source.Length -or $transfer.reused_bytes -ne 0)) {
        throw 'The guest did not download the starting world through Steam.'
    }
    if ($ExpectCacheHit -and (($transfer.network_bytes -ne 0) -or ($transfer.reused_bytes -lt $source.Length))) {
        throw 'The second guest session should reuse the intact cached save without downloading it.'
    }
    Write-Host "Save transfer: $($transfer.network_bytes) bytes downloaded, $($transfer.reused_bytes) bytes reused."
    Write-Host 'PASS. Both games applied remote movement and the guest received the shovel added after the starting save.'
    if ($CheckCartCargo) {
        & python -B (Join-Path $PSScriptRoot 'NetworkReport.py') $hostGame.Process.Id $guest.Process.Id --seconds 12
        & python -B (Join-Path $PSScriptRoot 'Test-CartCargo.py') $hostGame.Dir $guest.Dir
        if ($LASTEXITCODE) {throw 'Cart cargo check failed.'}
    }
    if ($CheckAnimations) {
        & python -B (Join-Path $PSScriptRoot 'Test-GuestAnimations.py') $hostGame.Process.Id $guest.Process.Id
        if ($LASTEXITCODE) {throw 'One or more animation checks failed.'}
    }
    if ($CheckFishing) {
        & python -B (Join-Path $PSScriptRoot 'Test-Fishing.py') $hostGame.Process.Id $guest.Process.Id
        $fishingFailed=$LASTEXITCODE -ne 0
        if ($fishingFailed -and !$CheckParty) {throw 'Fishing check failed.'}
    }
    if ($CheckVehicleSync) {
        & python -B (Join-Path $PSScriptRoot 'Test-VehicleSync.py') $hostGame.Dir $guest.Dir
        if ($LASTEXITCODE) {throw 'Vehicle sync checks failed.'}
    }
    if ($CheckVehicleTerrain) {
        & python -B (Join-Path $PSScriptRoot 'Test-VehicleTerrain.py') $hostGame.Dir $guest.Dir
        if ($LASTEXITCODE) {throw 'Vehicle terrain checks failed.'}
    }
    if ($CheckWorldStations) {
        & python -B (Join-Path $PSScriptRoot 'Test-WorldStations.py') $hostGame.Process.Id $guest.Process.Id
        if ($LASTEXITCODE) {throw 'Forge or checkout checks failed.'}
    }
    if ($ExtraSteamGuests) {
        $additional=@()
        for ($seat=2; $seat -le $ExtraSteamGuests+1; $seat++) {
            $env:HYDRONEER_STEAM_LOCAL_GUEST=[string]$seat
            $other=Start-MenuGame
            $games+=$other
            $additional+=$other
            Copy-Item -LiteralPath (Join-Path $hostGame.Dir 'friend-share.txt') -Destination (Join-Path $other.Dir 'test-join.txt')
            [IO.File]::WriteAllText((Join-Path $other.Dir 'menu-test.request'),'join')
        }
        foreach ($other in $additional) {
            Wait-Result $other 'friend-status.txt' 'CONNECTED '
            if ((Read-Result $other 'steam-handshake.log') -notmatch 'Steam handshake complete') {
                throw "Guest $($other.Process.Id) has no Steam handshake confirmation."
            }
            $result=Read-Result $other 'friend-download.json' | ConvertFrom-Json
            if ($result.network_bytes -ne $source.Length -or $result.reused_bytes -ne 0) {
                throw "Guest $($other.Process.Id) did not download a fresh copy of the starting save."
            }
            Write-Host "Guest $($other.Process.Id) downloaded $($result.network_bytes) bytes through Steam."
        }
        $expected=(2..(2+$ExtraSteamGuests)) -join ' '
        $before=@{}
        foreach ($g in $games) { $before[$g.Process.Id]=Read-Result $g 'applied.txt' }
        $deadline=[DateTime]::UtcNow.AddSeconds(25)
        do {
            $pending=@($games | Where-Object {
                $value=Read-Result $_ 'applied.txt'
                !$value -or $value -eq $before[$_.Process.Id]
            })
            $allPeers=(Read-Result $hostGame 'peers.txt').Trim() -eq $expected
            if ($allPeers -and !$pending.Count) {break}
            Start-Sleep -Milliseconds 400
        } while ([DateTime]::UtcNow -lt $deadline)
        if (!$allPeers -or $pending.Count) {
            throw 'The host did not keep each guest connected and applying live player updates.'
        }
        Write-Host "PASS. All $($games.Count) games applied live poses. Host peers: $expected."
    }
    if ($CheckParty) {
        $third=Start-MenuGame
        $games+=$third
        Copy-Item -LiteralPath (Join-Path $hostGame.Dir 'friend-share.txt') -Destination (Join-Path $third.Dir 'test-join.txt')
        [IO.File]::WriteAllText((Join-Path $third.Dir 'menu-test.request'),'join')
        Wait-Result $third 'friend-status.txt' 'CONNECTED '
        & python -B (Join-Path $PSScriptRoot 'Test-Party.py') $hostGame.Dir $guest.Dir $third.Dir
        if ($LASTEXITCODE) {throw 'Three-client party checks failed.'}
        & $launcher -ClientId $guest.Process.Id -CloseClient
        if (!$guest.Process.WaitForExit(15000)) {throw 'The departing guest did not close.'}
        & python -B (Join-Path $PSScriptRoot 'Test-Party.py') $hostGame.Dir $third.Dir
        if ($LASTEXITCODE) {throw 'Surviving players lost synchronization.'}
    }
    if ($fishingFailed) {throw 'Fishing check failed.'}
} finally {
    [array]::Reverse($games)
    foreach ($g in $games) {
        if (!$g.Process.HasExited) {
            & $launcher -ClientId $g.Process.Id -CloseClient
            if (!$g.Process.WaitForExit(10000)) {
                Write-Warning "Closing stalled disposable test client $($g.Process.Id)."
                $g.Process.Kill()
                $g.Process.WaitForExit()
            }
        }
    }
    $env:HYDRONEER_MENU_TEST=$testFlag
    $env:HYDRONEER_STEAM_LOOPBACK_TEST=$steamFlag
    $env:HYDRONEER_STEAM_LOCAL_GUEST=$steamSeat
    $env:HYDRONEER_MENU_TEST_DIRECT=$directFlag
    $tempRoot=[IO.Path]::GetTempPath().TrimEnd('\')
    if ((Split-Path $seed -Parent) -eq $tempRoot -and (Split-Path $seed -Leaf) -match '^HydroFriendMenu-[a-f0-9]{32}$' -and (Test-Path -LiteralPath $seed)) {
        Remove-Item -LiteralPath $seed -Recurse -Force
    }
}
