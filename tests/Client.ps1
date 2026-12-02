[CmdletBinding(DefaultParameterSetName='Query')]
param(
    [Parameter(Mandatory, ParameterSetName='Launch')][switch]$StartClient,
    [Parameter(ParameterSetName='Query')][int]$ClientId,
    [Parameter(ParameterSetName='Launch')][switch]$Headless,
    [Parameter(ParameterSetName='Launch')][ValidateCount(4,4)][int[]]$WindowBounds,
    [Parameter(ParameterSetName='Launch')][switch]$MovementTest,
    [Parameter(ParameterSetName='Launch')][switch]$ObserveTest,
    [Parameter(ParameterSetName='Launch')][ValidateSet('A','B')][string]$PlaySeat,
    [Parameter(ParameterSetName='Launch')][string]$SeedProfile,
    [Parameter(ParameterSetName='Launch')][ValidatePattern('^[^\\/:*?"<>|]+$')][string]$LoadSave,
    [Parameter(ParameterSetName='Launch')][ValidatePattern('^[a-zA-Z0-9_-]{1,64}$')][string]$NewCreative,
    [Parameter(ParameterSetName='Launch')][switch]$LoadCreative,
    [Parameter(ParameterSetName='Query')][switch]$CloseClient
)
$ErrorActionPreference = 'Stop'
$root = Join-Path $env:LOCALAPPDATA 'HydroMultiplayer\Clients'
if ($StartClient) {
    if ($NewCreative -and (!$PlaySeat -or $LoadSave)) { throw 'Select a play seat and one world to launch.' }
    $dir = (New-Item -ItemType Directory -Path (Join-Path $root ([guid]::NewGuid().ToString('N'))) -Force).FullName
    if ($SeedProfile) {
        $saved=Join-Path $dir 'Profile\Saved'
        New-Item -ItemType Directory -Path $saved -Force | Out-Null
        foreach ($sub in 'SaveGames','Config') {
            $source=Join-Path $SeedProfile "Saved\$sub"
            if (Test-Path $source) { Copy-Item -LiteralPath $source -Destination $saved -Recurse }
        }
    }
    $width = 800
    $height = 500
    if ($WindowBounds) { $windowX, $windowY, $width, $height = $WindowBounds }
    if (!$Headless) {
        # Hydroneer reapplies its saved r.setres after processing -windowed.
        $config = Join-Path $dir 'Profile\Saved\Config\WindowsNoEditor'
        New-Item -ItemType Directory -Path $config -Force | Out-Null
        if (!('HydroPlaytest.Ini' -as [type])) {
            Add-Type -Namespace HydroPlaytest -Name Ini -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet=System.Runtime.InteropServices.CharSet.Unicode, SetLastError=true)]
public static extern bool WritePrivateProfileString(string section, string key, string value, string path);
'@
        }
        $settings = @{
            'Settings.ini' = @{'r.setres'="${width}x${height}w"}
            'GameUserSettings.ini' = @{
                FullscreenMode=2; LastConfirmedFullscreenMode=2; Version=5
                ResolutionSizeX=$width; LastUserConfirmedResolutionSizeX=$width
                ResolutionSizeY=$height; LastUserConfirmedResolutionSizeY=$height
            }
        }
        foreach ($file in $settings.Keys) {
            $section = if ($file -eq 'Settings.ini') {'Settings'} else {'/Script/Engine.GameUserSettings'}
            $path = Join-Path $config $file
            foreach ($key in $settings[$file].Keys) {
                if (![HydroPlaytest.Ini]::WritePrivateProfileString($section,$key,[string]$settings[$file][$key],$path)) {
                    throw "Could not set $key in $path."
                }
            }
        }
    }
    $repo = Split-Path $PSScriptRoot -Parent
    $gameRoot = Split-Path $repo -Parent
    $relativeExe = 'Mining\Binaries\Win64\Mining-Win64-Shipping.exe'
    if (!(Test-Path -LiteralPath (Join-Path $gameRoot $relativeExe) -PathType Leaf)) {
        $gameRoot = & (Join-Path $repo 'installer\Setup.ps1') -DetectOnly
        if (!$gameRoot) { throw 'Run the multiplayer setup and select your Hydroneer game folder.' }
    }
    $exe = (Resolve-Path -LiteralPath (Join-Path $gameRoot $relativeExe)).Path
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $exe
    $info.WorkingDirectory = Split-Path $exe
    $info.UseShellExecute = $false
    $info.EnvironmentVariables['HYDRONEER_DIAGNOSTICS_DIR'] = $dir
    $info.EnvironmentVariables['HYDRONEER_MOD_SCRIPTS'] = Join-Path (Split-Path $exe) 'Mods\HydroMultiplayer\Scripts'
    if ($NewCreative) {
        if (Test-Path -LiteralPath (Join-Path $dir "Profile\Saved\SaveGames\$NewCreative")) { throw 'The creative slot already exists.' }
        $info.EnvironmentVariables['HYDRONEER_NEW_CREATIVE']=$NewCreative
    }
    if ($LoadSave) {
        $level=Join-Path $dir "Profile\Saved\SaveGames\$LoadSave\Level.sav"
        if (!$PlaySeat -or !(Test-Path -LiteralPath $level -PathType Leaf)) {throw "Launch with a play seat and a seeded profile containing the requested save."}
        $info.EnvironmentVariables['HYDRONEER_LOAD_SAVE']=$LoadSave
    }
    if ($LoadCreative) {
        if (!$LoadSave) { throw 'LoadCreative requires a saved world.' }
        $info.EnvironmentVariables['HYDRONEER_LOAD_CREATIVE']='1'
    }
    if ($PlaySeat) {
        $info.EnvironmentVariables['HYDRONEER_PLAY_SEAT'] = $PlaySeat
        [IO.File]::WriteAllText((Join-Path $dir 'seat.txt'), $PlaySeat)
    }
    if ($ObserveTest) { $info.EnvironmentVariables['HYDRONEER_OBSERVE_TEST'] = '1' }
    if ($MovementTest) { $info.EnvironmentVariables['HYDRONEER_MOVEMENT_TEST'] = '1' }
    $info.Arguments = "-windowed -ResX=$width -ResY=$height" + ' -UserDir="' + (Join-Path $dir 'Profile') + '"'
    if ($Headless) { $info.Arguments += ' -nullrhi -nosound -unattended' }
    elseif ($WindowBounds) { $info.Arguments += " -WinX=$windowX -WinY=$windowY" }
    $client = [Diagnostics.Process]::Start($info)
    [IO.File]::WriteAllText((Join-Path $dir 'process.txt'), "$($client.Id) $($client.StartTime.ToFileTimeUtc())")
    Write-Output "Started diagnostic client $($client.Id)"
    return
}
$active = @(foreach ($dir in (Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue)) {
    $record = Join-Path $dir.FullName 'process.txt'
    if (!(Test-Path -LiteralPath $record)) { continue }
    $id, $started = ([IO.File]::ReadAllText($record) -split ' ')
    $client = Get-Process -Id $id -ErrorAction SilentlyContinue
    if ($client -and $client.StartTime.ToFileTimeUtc() -eq [long]$started -and (!$ClientId -or $client.Id -eq $ClientId)) {
        $dir
    }
})
if ($active.Count -ne 1) { throw "Found $($active.Count) matching clients. Launch with -StartClient or select one with -ClientId." }
$dir = $active[0].FullName
if ($CloseClient) {
    [IO.File]::WriteAllText((Join-Path $dir 'close.request'), 'quit')
    Write-Output "Requested graceful exit for client $ClientId. Save desired progress before closing."
    return
}
$ticket = [guid]::NewGuid().ToString('N')
$temp = Join-Path $dir "$ticket.tmp-request"
$reply = Join-Path $dir "$ticket.reply"
[IO.File]::WriteAllText($temp, $ticket)
try {
    [IO.File]::Move($temp, (Join-Path $dir 'positions.request'))
    $deadline = [datetime]::UtcNow.AddSeconds(40)
    while (!(Test-Path -LiteralPath $reply)) {
        if ([datetime]::UtcNow -ge $deadline) { throw 'Client timed out waiting for the game thread.' }
        Start-Sleep -Milliseconds 150
    }
    Get-Content -LiteralPath $reply
} finally {
    foreach ($path in $temp,$reply) { if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path } }
}






