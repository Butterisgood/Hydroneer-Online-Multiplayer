[CmdletBinding()]
param(
    [ValidateSet('Inspect','Frames','Placement','ShopPipe','Conveyor','Motor','Clear','Vehicle','Markets','Dialogue')][string]$Scenario='Inspect',
    [ValidateSet('A','B')][string[]]$BuilderSeat=@('A','B'),
    [int]$HostId,
    [int]$GuestId,
    [ValidateRange(1,60)][int]$Samples=3,
    [switch]$Json,
    [switch]$Assert
)
$ErrorActionPreference='Stop'
if(!$PSBoundParameters.ContainsKey('Samples') -and $Scenario -in 'Conveyor','Motor'){$Samples=16}
$root=Join-Path $env:LOCALAPPDATA 'HydroMultiplayer\Clients'
$seats=@{}
foreach($folder in (Get-ChildItem -LiteralPath $root -Directory)){
    $record=Get-Content (Join-Path $folder.FullName 'process.txt') -ErrorAction SilentlyContinue
    if(!$record){continue}
    $id,$born=$record -split ' '
    $game=Get-Process -Id $id -ErrorAction SilentlyContinue
    if(!$game -or $game.ProcessName -ne 'Mining-Win64-Shipping' -or $game.StartTime.ToFileTimeUtc() -ne [long]$born){continue}
    $pose=Get-Content (Join-Path $folder.FullName 'pose.txt') -ErrorAction SilentlyContinue
    if($pose -notmatch ' ([AB]) (?:idle|walk|back|run|air)'){continue}
    $seat=$Matches[1]
    if(($seat -eq 'A' -and $HostId -and $HostId -ne $id) -or ($seat -eq 'B' -and $GuestId -and $GuestId -ne $id)){continue}
    if($seats.ContainsKey($seat)){throw 'Multiple live pairs found. Supply -HostId and -GuestId.'}
    $seats[$seat]=$folder.FullName
}
if($seats.Count -ne 2){throw 'A connected managed host and guest are required.'}
function Start-Request($seat,$channel,$command) {
    $folder=$seats[$seat]
    $ticket=[guid]::NewGuid().ToString('N')
    $request=Join-Path $folder 'check.request'
    $reply=Join-Path $folder "$channel-$ticket.json"
    $temp=Join-Path $folder "$channel-$ticket.tmp"
    try {
        [IO.File]::WriteAllText($temp,"$channel $ticket $command")
        [IO.File]::Move($temp,$request)
    } finally {
        if(Test-Path -LiteralPath $temp){Remove-Item -LiteralPath $temp}
    }
    return [PSCustomObject]@{seat=$seat;command=$command;path=$reply}
}
function Receive-Reply($pending) {
    $reply=$pending.path
    try {
        $until=[DateTime]::UtcNow.AddSeconds(20)
        while(!(Test-Path -LiteralPath $reply)){
            if([DateTime]::UtcNow -gt $until){throw "Seat $($pending.seat) timed out during $($pending.command)"}
            Start-Sleep -Milliseconds 25
        }
        $state=[IO.File]::ReadAllText($reply)|ConvertFrom-Json
        if($state.error){throw "Seat $($pending.seat) failed during $($pending.command). $($state.error)"}
        return $state
    } finally {
        if(Test-Path -LiteralPath $reply){Remove-Item -LiteralPath $reply}
    }
}
function Request-State($seat,$command) { Receive-Reply (Start-Request $seat mine $command) }
if ($Scenario -eq 'ShopPipe') {
    function Wait-Pipe($builder,$phase,$id) {
        $peer=if ($builder -eq 'A') {'B'} else {'A'}
        $until=[datetime]::UtcNow.AddSeconds(9)
        do {
            $local=Request-State $builder inspect
            $source=@($local.items | Where-Object fixture -eq 'shopPipe')
            if ($source.Count -eq 1 -and $source[0].idSource -eq 'actor' -and $source[0].networkId) {
                $piece=$source[0]
                if ($id -and $piece.networkId -ne $id) {throw "Seat $builder changed the pipe's network ID during $phase"}
                $observer=Request-State $peer inspect
                $copy=@($observer.items | Where-Object { $_.networkId -eq $piece.networkId -and $_.idSource -eq 'actor' })
                if ($copy.Count -eq 1) {
                    $other=$copy[0]
                    if ($phase -eq 'held' -and !$other.placed -and $other.holder -eq $builder) { return $piece }
                    if ($phase -eq 'placed' -and $piece.placed -and $other.placed -and !$piece.hidden -and !$other.hidden) {
                        $posError=[Math]::Max([Math]::Abs($piece.position.x-$other.position.x),[Math]::Max([Math]::Abs($piece.position.y-$other.position.y),[Math]::Abs($piece.position.z-$other.position.z)))
                        $angles=@('pitch','yaw','roll' | ForEach-Object {
                            [Math]::Abs([Math]::IEEERemainder($piece.rotation.$_-$other.rotation.$_,360))
                        })
                        if ($posError -le 1 -and ($angles|Measure-Object -Maximum).Maximum -le 1) { return $piece }
                    }
                }
            }
            Start-Sleep -Milliseconds 150
        } while ([datetime]::UtcNow -lt $until)
        throw "Seat $builder pipe failed to converge during $phase. Source $($source | ConvertTo-Json -Compress -Depth 4) peer $($copy | ConvertTo-Json -Compress -Depth 4)"
    }
    $results=foreach ($builder in $BuilderSeat) {
        $null=Request-State $builder pipebuy
        $piece=Wait-Pipe $builder held $null
        foreach ($pass in 1,2) {
            if ($pass -eq 2) {
                $null=Request-State $builder pipegrab
                $null=Wait-Pipe $builder held $piece.networkId
            }
            $null=Request-State $builder pipepreview
            Start-Sleep -Milliseconds 850
            $null=Request-State $builder pipeconfirm
            $placed=Wait-Pipe $builder placed $piece.networkId
            [pscustomobject]@{seat=$builder;pass=$pass;pipeId=$placed.networkId;position=$placed.position;visibleOnBoth=$true}
        }
    }
    if ($Json) {ConvertTo-Json -InputObject @($results) -Depth 4} else {$results}
    return
}
if($Scenario -in 'Vehicle','Markets','Dialogue'){
    $subject=@{Vehicle='seat';Markets='market';Dialogue='dialogue'}[$Scenario]
    $requests=@(foreach($seat in 'A','B'){Start-Request $seat coop $subject})
    $pair=@(foreach($pending in $requests){
        $report=(Receive-Reply $pending).report -split "\n"
        [PSCustomObject]@{seat=$pending.seat;lines=$report}
    })
    if($Json){ConvertTo-Json -InputObject $pair -Depth 4}
    else{foreach($entry in $pair){Write-Output "Seat $($entry.seat)"; $entry.lines}}
    if($Assert -and $subject -eq 'market'){
        $prices=@(foreach($entry in $pair){
            $rows=@($entry.lines | Where-Object {$_ -match ' quote=|^stocks '})
            if($rows.Count -lt 2){throw "Seat $($entry.seat) has no loaded market board"}
            ($rows -replace ' basket=\d+$','') -join "`n"
        })
        if($prices[0] -cne $prices[1]){throw 'The stock tables, seller quotes or displayed demand differ'}
    }elseif($Assert -and $subject -eq 'dialogue'){
        foreach($entry in $pair){
            if(!($entry.lines -match '^wave=/Game/Sounds/NPC/') -or !($entry.lines -match 'playingAtStart=true')){
                throw "Seat $($entry.seat) has no recorded playing NPC greeting"
            }
        }
        foreach($field in 'npc','speaker','wave'){
            if(($pair[0].lines -match "^$field=")[0] -cne ($pair[1].lines -match "^$field=")[0]){
                throw "The latest NPC greetings differ on $field"
            }
        }
    }elseif($Assert){
        $drivers=@($pair | Where-Object {$_.lines[0] -match '^pawn=BP_HydroTruck_C_'})
        if($drivers.Count -gt 1){throw 'Both controllers possess the starter truck'}
        $free=if($drivers.Count){'false'}else{'true'}
        foreach($entry in $pair){
            if(!($entry.lines -match "^seatFree=$free ")){throw "Seat $($entry.seat) disagrees on native occupancy"}
            if($drivers.Count -and !($entry.lines -match '^seatFree=false highlightable=false outline=false hint=2 ')){
                throw "Seat $($entry.seat) still advertises the occupied truck"
            }
        }
    }
    return
}
if($Scenario -eq 'Frames'){
    $requests=@(foreach($seat in 'A','B'){Start-Request $seat frames current})
    $results=@(foreach($pending in $requests){Receive-Reply $pending})
    if($Json){ConvertTo-Json -InputObject $results -Depth 3}
    else{$results|Format-Table seat,heldStart,heldEnd,fps,p99Ms,worstMs,over50ms,voxelCalls,maxVoxelMs}
    return
}
if($Scenario -in 'Placement','Conveyor','Motor'){$null=Request-State A place; Start-Sleep -Milliseconds 1500}
if($Scenario -in 'Conveyor','Motor'){
    $supply=if($Scenario -eq 'Motor'){'motor'}else{'pressure'}
    $null=Request-State A $supply
    $null=Request-State A feed
}
if($Scenario -eq 'Clear'){$null=Request-State A clear;Start-Sleep -Milliseconds 1400}
$report=@(for($i=0;$i -lt $Samples;$i++){
    $when=[datetime]::UtcNow.ToString('o')
    $a=Request-State A inspect
    $b=Request-State B inspect
    [PSCustomObject]@{sample=$i+1;timeUtc=$when;host=$a;guest=$b}
    if($i+1 -lt $Samples){Start-Sleep -Milliseconds 200}
})
$checks=[ordered]@{}
if($Scenario -in 'Placement','Conveyor','Motor'){
    $last=$report[-1]
    $belts=@($last.host.belts | Where-Object {$_.fixture -in 'belt1','belt2'})
    $checks.HostPlacement=$belts.Count -eq 2 -and @($belts | Where-Object {!$_.placed -or !$_.parentId}).Count -eq 0
    $checks.GuestPlacement=$checks.HostPlacement
    foreach($belt in $belts){
        $peer=@($last.guest.belts | Where-Object {$_.networkId -and $_.networkId -eq $belt.networkId})
        if($peer.Count -ne 1 -or !$peer[0].placed -or $peer[0].parentId -ne $belt.parentId){$checks.GuestPlacement=$false}
    }
    if($Scenario -in 'Conveyor','Motor'){
        $checks.HostPowered=$checks.HostPlacement -and @($belts | Where-Object {$_.pressure -le 0 -or $_.speed -le 0}).Count -eq 0
        $peers=@($last.guest.belts|Where-Object {$_.networkId -in $belts.networkId})
        $checks.GuestPowered=$peers.Count -eq 2 -and @($peers|Where-Object {$_.pressure -le 0 -or $_.speed -le 0}).Count -eq 0
        $ore=@($last.host.items | Where-Object {$_.fixture -eq 'ore'}) | Select-Object -First 1
        foreach($side in 'host','guest'){
            $first=$belts|Where-Object {$_.fixture -eq 'belt1'}
            $second=$belts|Where-Object {$_.fixture -eq 'belt2'}
            $entered=$false
            $transferred=$false
            $exited=$false
            if($ore.networkId){
                foreach($frame in $report){
                    $occupied=@($frame.$side.belts | Where-Object {$ore.networkId -in @($_.members.networkId)})
                    if($first.networkId -in $occupied.networkId){$entered=$true}
                    if($entered -and $second.networkId -in $occupied.networkId){$transferred=$true}
                    if($transferred -and !$occupied.Count -and $ore.networkId -in $frame.$side.items.networkId){$exited=$true}
                }
            }
            $checks["${side}Entered"]=$entered
            $checks["${side}ReachedSecondBelt"]=$transferred
            $checks["${side}Exited"]=$exited
        }
    }
}
if($Json){[PSCustomObject]@{scenario=$Scenario;checks=$checks;samples=$report}|ConvertTo-Json -Depth 12}
else {
    foreach($sample in $report){
        foreach($side in 'host','guest'){
            $state=$sample.$side
            Write-Output ("{0} {1}   {2} items   {3} belts" -f $sample.sample,$side,$state.items.Count,$state.belts.Count)
            foreach($belt in $state.belts){
                $onBelt=@($belt.members | ForEach-Object {"$($_.class) #$($_.networkId)"}) -join ', '
                $p=$belt.position
                Write-Output ("  {0} #{1} at ({2:N0}, {3:N0}, {4:N0})  placed={5} parent={6} pressure={7} speed={8} cargo=[{9}]" -f $belt.actor,$belt.networkId,$p.x,$p.y,$p.z,$belt.placed,$belt.hookedTo,$belt.pressure,$belt.speed,$onBelt)
            }
        }
    }
    foreach($k in $checks.Keys){Write-Output ("{0} = {1}" -f $k,$checks[$k])}
}
if($Assert -and $checks.Values -contains $false){throw "One or more $Scenario checks failed. See the captured states above."}
