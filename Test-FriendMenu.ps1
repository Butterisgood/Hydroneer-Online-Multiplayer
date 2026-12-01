[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Level,
    [string]$Slot='ImportedWorldFresh',
    [switch]$ExpectCacheHit,
    [switch]$CheckAnimations,
    [switch]$CheckFishing,
    [switch]$CheckParty
)
$ErrorActionPreference='Stop'
if ($Slot -notmatch '^[\w -]{1,60}$') {throw 'Give the isolated test slot a simple display name.'}
$source=Get-Item -LiteralPath $Level
if ($source.Name -ne 'Level.sav') {throw 'Select the Level.sav to use for testing.'}
$launcher=Join-Path $PSScriptRoot 'Client.ps1'
$clients=Join-Path $env:LOCALAPPDATA 'HydroMultiplayer\Clients'
$seed=Join-Path ([IO.Path]::GetTempPath()) ('HydroFriendMenu-'+[Guid]::NewGuid().ToString('N'))
$games=@()
$testFlag=$env:HYDRONEER_MENU_TEST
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
    $seedSlot=New-Item -ItemType Directory -Path (Join-Path $seed "Saved\SaveGames\$Slot") -Force
    Copy-Item -LiteralPath $source.FullName -Destination $seedSlot.FullName
    $hostGame=Start-MenuGame $seed
    $games+=$hostGame
    [IO.File]::WriteAllText((Join-Path $hostGame.Dir 'menu-test.request'),"host $Slot")
    Wait-Result $hostGame 'friend-status.txt' 'WAITING '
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
    $transfer=Read-Result $guest 'friend-download.json' | ConvertFrom-Json
    if ($ExpectCacheHit -and (($transfer.network_bytes -ne 0) -or ($transfer.reused_bytes -lt $source.Length))) {
        throw 'The second guest session should reuse the intact cached save without downloading it.'
    }
    Write-Host "Save transfer: $($transfer.network_bytes) bytes downloaded, $($transfer.reused_bytes) bytes reused."
    Write-Host 'PASS. Both games applied remote movement and the guest received the shovel added after the starting save.'
    if ($CheckAnimations) {
        & python -B (Join-Path $PSScriptRoot 'Test-GuestAnimations.py') $hostGame.Process.Id $guest.Process.Id
        if ($LASTEXITCODE) {throw 'One or more animation checks failed.'}
    }
    if ($CheckFishing) {
        & python -B (Join-Path $PSScriptRoot 'Test-Fishing.py') $hostGame.Process.Id $guest.Process.Id
        $fishingFailed=$LASTEXITCODE -ne 0
        if ($fishingFailed -and !$CheckParty) {throw 'Fishing check failed.'}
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
    $tempRoot=[IO.Path]::GetTempPath().TrimEnd('\')
    if ((Split-Path $seed -Parent) -eq $tempRoot -and (Split-Path $seed -Leaf) -match '^HydroFriendMenu-[a-f0-9]{32}$' -and (Test-Path -LiteralPath $seed)) {
        Remove-Item -LiteralPath $seed -Recurse -Force
    }
}
