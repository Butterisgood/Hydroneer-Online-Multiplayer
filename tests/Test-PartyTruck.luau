local make=require("../HydroMultiplayer/Scripts/StarterTruck")
local ids={"2","3","4"}
local inbound,out={},{}
local peers={ids=function() return ids end,has=function(id) return table.find(ids,id)~=nil end,
    take=function(id) local x=inbound[id]; inbound[id]=nil; return x end,
    publish=function(id,_,value) out[id]=value end}
local function obj(id,props)
    props=props or {}; props.IsValid=function() return true end; props.GetAddress=function() return id end
    return props
end
local noop=function() end
local vec={X=0,Y=0,Z=0}
local rot={Pitch=0,Yaw=0,Roll=0}
local world=obj(1)
local body=obj(2,{GetPhysicsLinearVelocity=function() return vec end,GetPhysicsAngularVelocityInDegrees=function() return vec end,
    IsSimulatingPhysics=function() return false end,SetPhysicsLinearVelocity=noop,SetPhysicsAngularVelocityInDegrees=noop})
local truck=obj(3,{GetWorld=function() return world end,IsActorBeingDestroyed=function() return false end,
    GetClass=function() return {GetFName=function() return {ToString=function() return "BP_HydroTruck_C" end} end} end,
    Body=body,K2_GetActorLocation=function() return vec end,K2_GetActorRotation=function() return rot end,
    Fuel=1,SteeringAngle=0,bHeadlightsOn=false,bIgnition=false,AttachPawnToVehicle=noop,PostPlayerAttached=noop,
    DetachPawnFromVehicle=noop,FreezePhysics=noop})
local char=obj(4,{CharacterMovement={AddTickPrerequisiteActor=noop,IsFalling=function() return true end},bIsCrouched=false})
local c=obj(5,{Pawn=char,GetWorld=function() return world end,ExitVehicle=function(s) s.Pawn=char end})
local now=0
local globals={HydroPeers=peers}
setfenv(make,setmetatable({_G=globals,os={getenv=function() return "" end},FName=function(s) return s end,
    dofile=function(path)
        if path:find("TruckMotion") then return function() return {push=noop,reset=noop} end end
        return {capture=noop}
    end,StaticFindObject=function(path)
        if path:find("GameplayStatics") then return {GetRealTimeSeconds=function() return now end} end
    end,RegisterHook=noop,FindAllOf=function() return {truck} end
},{__index=getfenv(make)}))
local host=make("A",noop,noop,function() return true end)
local chassis="0 0 0 0 0 0 1 0 0 0 0 0 0 0 0 0 1"
local function input(id,seq,claim,active)
    inbound[id]=string.format("T4 %d 0 %d %d 0 - - %s",seq,claim,active and 1 or 0,chassis)
end
local function tick() now+=0.1; host.tick(c,char) end
input("3",1,1,true)
tick()
assert(out["2"]:match("^U1;2;P3;") and out["3"]:match("^U1;3;P3;") and out["4"]:match("^U1;4;P3;"))
assert(host.riding("3") and not host.riding("4") and not host.riding())
local avatars={}
for i=2,4 do avatars[tostring(i)]=obj(i+10,{SetActorEnableCollision=noop,Controller=nil,bIsCrouched=false}) end
host.present(avatars["2"],function(id) return avatars[id] end)
assert(truck.PlayerCharacter==avatars["3"] and truck.bCanHighlight==false)
input("2",1,1,true)
input("4",1,1,true)
tick()
assert(out["2"]:find("T4 2 0 0 0 1 A ",1,true) and host.riding("3"))
-- The additional observer learns the exact driver and rejects a simultaneous local claim.
local guestPacket=out["4"]
globals.HydroPeers=nil
local guest=make("B",function() return guestPacket end,noop,function() return true end)
c.Pawn=truck
guest.tick(c,char)
assert(c.Pawn==char and guest.riding("3") and not guest.riding())
ids={"2","4"}
tick()
assert(out["2"]:match("^U1;2;%-;") and not host.riding("3"))
input("4",2,2,true)
tick()
assert(host.riding("4"))
input("4",3,2,false)
tick()
assert(not host.riding("4") and out["2"]:match("^U1;2;%-;"))
print("Independent truck claims, spectator driver identity, disputed entry, driver departure and reentry passed")
