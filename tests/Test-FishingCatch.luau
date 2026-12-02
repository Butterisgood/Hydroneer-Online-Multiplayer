local makeFish=require("../HydroMultiplayer/Scripts/FishingCatch")
local makeActions=require("../HydroMultiplayer/Scripts/ContainerActions")
local input
local function take()
    local line=input
    input=nil
    return line
end
local host=makeActions("A",take,function() end,{},{})
local function valid() return true end
local function invalid() return false end
local rod={IsValid=valid,IsActorBeingDestroyed=invalid,["PaidFor?"]=true,SpawnType=0,Luck=5,
    BeingStoredBy={IsValid=invalid},StaticMesh={K2_GetComponentLocation=function() return {X=0,Y=0,Z=0} end}}
local catches=0
rod.AC_ResourceSpawn={SpawnFishByLuck=function(_,pos,luck)
    assert(pos.X==0 and luck==5)
    catches+=1
end}
local records={[7]={class="BP_Rod_C",actor=rod,owner="B"}}
local peer={IsValid=valid,IsActorBeingDestroyed=invalid,K2_GetActorLocation=function() return {X=200,Y=0,Z=0} end}
local fishing=makeFish("A",host,records,{},function() end,valid)
local function attempt(seq)
    input=seq.." 7 0 craft catch_fish"
    host.host(nil,seq,function(verb,id,tool)
        assert(verb=="catch_fish")
        return fishing.perform(id,tool,peer,nil,seq)
    end)
end
attempt(1)
attempt(1)
assert(catches==1 and host.ack==1)
records[7].owner="A"
attempt(2)
assert(catches==1 and host.ack==2)
records[7].owner="B"
assert(fishing.perform(7,0,peer,7,3)=="unavailable")
peer.K2_GetActorLocation=function() return {X=1000,Y=0,Z=0} end
assert(fishing.perform(7,0,peer,nil,3)=="out_of_reach")
assert(catches==1)
-- Independent guests both start at sequence 1. Neither can claim the other's rod.
peer.K2_GetActorLocation=function() return {X=0,Y=0,Z=0} end
local first=makeActions("A",take,function() end,{},{})
local second=makeActions("A",take,function() end,{},{})
records[7].owner="P2"
records[8]={class="BP_Rod_C",actor=rod,owner="P3"}
local function remote(stream,owner,id)
    input="1 "..id.." 0 craft catch_fish"
    stream.host(nil,1,function(_,target,tool) return fishing.perform(target,tool,peer,nil,1,owner) end,owner)
end
remote(first,"P2",7)
remote(second,"P3",8)
remote(second,"P3",8)
assert(first.ack==1 and second.ack==1 and catches==3)
assert(fishing.perform(7,0,peer,nil,1,"P3")=="unavailable")
records[7].owner,records[7].lastGuestTick,records[7].lastGuestOwner="-",1,"P2"
assert(fishing.perform(7,0,peer,nil,2,"P3")=="wait" and catches==3)
print("Successful guest catch rolled once with host rod luck; competing ownership, distant requests and retries checked.")
