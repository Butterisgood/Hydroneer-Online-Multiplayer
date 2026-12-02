[CmdletBinding(DefaultParameterSetName='Existing')]
param(
    [Parameter(Mandatory,ParameterSetName='Existing')][string]$SeedProfile,
    [Parameter(Mandatory,ParameterSetName='Existing')][string]$LoadSave,
    [Parameter(ParameterSetName='Existing')][switch]$LoadCreative,
    [Parameter(Mandatory,ParameterSetName='Creative')][ValidatePattern('^[a-zA-Z0-9_-]{1,64}$')][string]$NewCreative,
    [switch]$Headless
)
$ErrorActionPreference = 'Stop'
$clients = @()
$folders = @()
$root = Join-Path $env:LOCALAPPDATA 'HydroMultiplayer\Clients'
$slot = if ($NewCreative) { $NewCreative } else { $LoadSave }
try {
    foreach ($seat in 'A','B') {
        $options = @{StartClient=$true; PlaySeat=$seat; Headless=$Headless}
        if ($NewCreative -and $seat -eq 'A') {
            $options.NewCreative = $NewCreative
        } else {
            $options.SeedProfile = if ($NewCreative) { Join-Path $folders[0].FullName 'Profile' } else { $SeedProfile }
            $options.LoadSave = $slot
            $options.LoadCreative = [bool]($NewCreative -or $LoadCreative)
        }
        $message = & (Join-Path $PSScriptRoot 'Client.ps1') @options
        if ($message -notmatch '^Started diagnostic client (\d+)$') { throw "Unexpected launcher result $message" }
        $clientId = [int]$Matches[1]
        $clients += $clientId
        $process = Get-Process -Id $clientId
        $record = "$clientId $($process.StartTime.ToFileTimeUtc())"
        $folder = Get-ChildItem $root -Directory | Where-Object {
            $file = Join-Path $_.FullName 'process.txt'
            (Test-Path -LiteralPath $file) -and ([IO.File]::ReadAllText($file) -eq $record)
        }
        if (@($folder).Count -ne 1) { throw "Could not identify profile for $clientId" }
        $folders += $folder
        $deadline = [datetime]::UtcNow.AddSeconds(100)
        $status = Join-Path $folder.FullName 'load-status.txt'
        while ((Get-Content -LiteralPath $status -Raw -ErrorAction SilentlyContinue) -ne "Ready $slot") {
            if ($process.HasExited) { throw "Seat $seat exited with code $($process.ExitCode) while loading $slot" }
            if ([datetime]::UtcNow -ge $deadline) { throw "Timed out loading $slot in $($folder.Name)" }
            Start-Sleep -Milliseconds 250
        }
        if (($NewCreative -or $LoadCreative) -and (Get-Content -Raw (Join-Path $folder.FullName 'world-mode.txt')) -ne 'creative') {
            throw "Seat $seat did not enter creative mode"
        }
        if ($NewCreative -and $seat -eq 'A') {
            # EMS completes its initial save before it enables saving on the controller.
            foreach ($name in 'Level.sav','Player.sav','SaveData.sav') {
                $file = Join-Path $folder.FullName "Profile\Saved\SaveGames\$slot\$name"
                if (!(Test-Path -LiteralPath $file -PathType Leaf) -or (Get-Item -LiteralPath $file).Length -eq 0) {
                    throw "Missing initial host save file $name"
                }
            }
        }
    }
    if (!$Headless) {
        & python.exe -B (Join-Path $PSScriptRoot 'PairWindows.py') $clients[0] $clients[1]
        if ($LASTEXITCODE -ne 0) { Write-Warning "Windows could not arrange the playtest windows." }
    }
    & (Join-Path $PSScriptRoot 'Connect-Pair.ps1') -FirstClientId $clients[0] -SecondClientId $clients[1]
    Write-Output "Host $($clients[0]), guest $($clients[1]), save $slot"
} catch {
    foreach ($clientId in $clients) {
        if (Get-Process -Id $clientId -ErrorAction SilentlyContinue) {
            try { & (Join-Path $PSScriptRoot 'Client.ps1') -CloseClient -ClientId $clientId }
            catch { Write-Warning "Could not close playtest client $clientId" }
        }
    }
    throw
}
