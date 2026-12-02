[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Level,
    [ValidateRange(2,4)][int]$ClientCount=4
)

$ErrorActionPreference='Stop'
$source=Get-Item -LiteralPath $Level
if ($source.PSIsContainer -or $source.Name -ne 'Level.sav') { throw 'Select a Level.sav file.' }
if (Get-Process -Name 'Mining-Win64-Shipping' -ErrorAction SilentlyContinue) {
    throw 'Close Hydroneer before launching the local Steam party.'
}

Add-Type -AssemblyName System.Windows.Forms
$area=[Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$gap=8
$rows=[int][Math]::Ceiling($ClientCount/2)
$tileWidth=[int][Math]::Floor(($area.Width-3*$gap)/2)
$tileHeight=[int][Math]::Floor(($area.Height-($rows+1)*$gap)/$rows)
$width=$tileWidth-18
$height=$tileHeight-37
if ($width -lt 620 -or $height -lt 360) { throw 'The display work area is too small for this window layout.' }

$launcher=Join-Path $PSScriptRoot 'Client.ps1'
$tempRoot=[IO.Path]::GetTempPath().TrimEnd('\')
$seed=Join-Path $tempRoot ('HydroSteamParty-'+[Guid]::NewGuid().ToString('N'))
$menuFlag=$env:HYDRONEER_MENU_TEST
$steamFlag=$env:HYDRONEER_STEAM_LOOPBACK_TEST
$steamSeat=$env:HYDRONEER_STEAM_LOCAL_GUEST
try {
    $slot=New-Item -ItemType Directory -Path (Join-Path $seed 'Saved\SaveGames\Standalone Four Client Test') -Force
    Copy-Item -LiteralPath $source.FullName -Destination (Join-Path $slot.FullName 'Level.sav')
    $env:HYDRONEER_MENU_TEST=$null
    $env:HYDRONEER_STEAM_LOOPBACK_TEST='1'
    $state=Join-Path $env:LOCALAPPDATA 'HydroMultiplayer'
    $clients=Join-Path $state 'Clients'
    $results=for ($i=0; $i -lt $ClientCount; $i++) {
        $env:HYDRONEER_STEAM_LOCAL_GUEST=[string][Math]::Max(1,$i)
        $x=$area.X+$gap+($i%2)*($tileWidth+$gap)
        $y=$area.Y+$gap+[int][Math]::Floor($i/2)*($tileHeight+$gap)
        $parameters=@{StartClient=$true; WindowBounds=@($x,$y,$width,$height)}
        if ($i -eq 0) { $parameters.SeedProfile=$seed }
        $line=& $launcher @parameters
        if ($line -notmatch '(\d+)$') { throw "Could not identify the launched process: $line" }
        $process=Get-Process -Id ([int]$Matches[1])
        $record="$($process.Id) $($process.StartTime.ToFileTimeUtc())"
        $folder=Get-ChildItem -LiteralPath $clients -Directory |
            Where-Object {
                $file=Join-Path $_.FullName 'process.txt'
                [IO.File]::Exists($file) -and [IO.File]::ReadAllText($file) -ceq $record
            } | Select-Object -First 1
        if (!$folder) { throw "Could not identify the test profile for process $($process.Id)." }
        [pscustomobject]@{Seat=$i+1;Pid=$process.Id;X=$x;Y=$y;Directory=$folder.FullName}
        Start-Sleep -Milliseconds 600
    }
    $results | ConvertTo-Json -Depth 3 | Set-Content -LiteralPath (Join-Path $state 'local-steam-party.json')
    $pids=@($results | ForEach-Object { $_.Pid })
    $python=Join-Path $state 'FriendRuntime\python.exe'
    if (!(Test-Path -LiteralPath $python -PathType Leaf)) { $python=(Get-Command python.exe).Source }
    & $python -B (Join-Path $PSScriptRoot 'PairWindows.py') --grid @pids
    if ($LASTEXITCODE) { throw 'Could not arrange the launched game windows.' }
    $results
} finally {
    $env:HYDRONEER_MENU_TEST=$menuFlag
    $env:HYDRONEER_STEAM_LOOPBACK_TEST=$steamFlag
    $env:HYDRONEER_STEAM_LOCAL_GUEST=$steamSeat
    if (Test-Path -LiteralPath $seed -PathType Container) {
        $resolved=(Resolve-Path -LiteralPath $seed).ProviderPath
        if ((Split-Path $resolved -Parent) -eq $tempRoot -and (Split-Path $resolved -Leaf) -match '^HydroSteamParty-[a-f0-9]{32}$') {
            Remove-Item -LiteralPath $resolved -Recurse -Force
        }
    }
}
