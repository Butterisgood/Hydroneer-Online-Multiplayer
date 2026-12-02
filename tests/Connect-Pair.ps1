param([Parameter(Mandatory)][int]$FirstClientId, [Parameter(Mandatory)][int]$SecondClientId)
$ErrorActionPreference = 'Stop'
if ($FirstClientId -eq $SecondClientId) { throw 'Select two distinct game processes.' }
$root = Join-Path $env:LOCALAPPDATA 'HydroMultiplayer\Clients'
$folders = foreach ($clientId in $FirstClientId,$SecondClientId) {
    $process = Get-Process -Id $clientId
    $record = "$clientId $($process.StartTime.ToFileTimeUtc())"
    $matches = @(Get-ChildItem $root -Directory | Where-Object {
        $file = Join-Path $_.FullName 'process.txt'
        (Test-Path $file) -and ([IO.File]::ReadAllText($file) -eq $record)
    })
    if ($matches.Count -ne 1) { throw "No managed session for process $clientId" }
    $matches[0].FullName
}
foreach ($folder in $folders) {
    if (Test-Path -LiteralPath (Join-Path $folder 'disconnected.txt')) {
        throw 'This session has ended. Launch fresh playtest clients to form a new pair.'
    }
}
foreach ($folder in $folders) {
    if (!(Test-Path (Join-Path $folder 'pose.txt'))) {
        [IO.File]::WriteAllText((Join-Path $folder 'arrange.request'), 'start')
    }
}
$relay = Start-Process -FilePath (Get-Command python.exe).Source -WindowStyle Hidden -ArgumentList @(
    '-B', ('"' + (Join-Path (Split-Path $PSScriptRoot -Parent) 'network\LivePair.py') + '"'), ('"' + $folders[0] + '"'), ('"' + $folders[1] + '"')
) -RedirectStandardError (Join-Path $folders[0] 'relay-error.log') -PassThru
Write-Output "Relay PID $($relay.Id)"
