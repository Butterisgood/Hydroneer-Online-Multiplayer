-- Run with the Luau CLI from the playtest project.
local movement=require("../HydroMultiplayer/Scripts/NpcMovement")
local assets={}
local function asset(name)
    local path="/Game/Joe_Characters/Animations/NPC/"..name.."."..name
    local a={IsValid=function() return true end,GetFullName=function() return "AnimSequence "..path end,
        GetFName=function() return {ToString=function() return name end} end}
    assets[path]=a
    return a
end
local sit,lean=asset("NPC_Sitting01"),asset("NPC_Leaning02")
local poses=require("../HydroMultiplayer/Scripts/NpcPoses")(function(path) return assets[path] end,function() error("Unknown asset load") end)
local function mesh()
    local a={PoseMode=0,PoseBlendTime=0,calls=0}
    function a:IsValid() return true end
    function a:GetAddress() return 19 end
    function a:GetClass() return {GetFName=function() return {ToString=function() return "ABP_HydroGuy_C" end} end} end
    function a:UpdatePose(obj,mode,blend)
        self.calls+=1
        self["HasPose?"],self.Pose,self.PoseMode,self.PoseBlendTime=true,obj,mode,blend
    end
    function a:ClearPose() self.calls+=1; self.Pose=nil end
    function a:SetBasePose(obj) self["HasBasePose?"],self.BasePose=true,obj end
    return {IsValid=a.IsValid,GetAnimationMode=function() return 0 end,GetAnimInstance=function() return a end,anim=a}
end
local function npc(x)
    local m={MovementMode=1,tick=true}
    function m:IsValid() return true end
    function m:IsComponentTickEnabled() return self.tick end
    function m:SetComponentTickEnabled(t) self.tick=t end
    local n={x=x,y=0,z=10,yaw=0,vx=0,CharacterMovement=m,RootComponent={},bUseControllerRotationYaw=true,Mesh=mesh()}
    function n:GetAddress() return 75 end
    function n:IsValid() return true end
    function n:K2_GetActorLocation() return {X=self.x,Y=self.y,Z=self.z} end
    function n:K2_GetActorRotation() return {Yaw=self.yaw} end
    function n:GetVelocity() return {X=self.vx,Y=0,Z=0} end
    function n:WasRecentlyRendered() return false end
    function n:K2_SetActorLocationAndRotation(p,r) self.x,self.y,self.z,self.yaw=p.X,p.Y,p.Z,r.Yaw end
    return n
end
local function world(address)
    local w={GetAddress=function() return address end}
    return {GetWorld=function() return w end}
end
local id="C514FE52148CCA4B330C6182DAC476A4"
local host,guest=npc(100),npc(5000)
local path={tick=true}
function path:IsValid() return true end
function path:GetAddress() return 52 end
function path:IsComponentTickEnabled() return self.tick end
function path:SetComponentTickEnabled(v) self.tick=v end
guest.Controller={IsValid=function() return true end,IsA=function() return true end,
    StopMovement=function() end,PathFollowingComponent=path}
local hostActors={[id]={address=75,npc=host}}
local guestActors={[id]={address=75,npc=guest}}
local c=world(45)
local wire,lastPacket
local function take()
    local result=wire
    wire=nil
    return result
end
local sender=movement("A",string.rep("a",32),function() end,function(_,out) wire=out; lastPacket=out end,nil,poses)
local receiver=movement("B",string.rep("b",32),take,function() end,{},poses)
local function step(t)
    sender.tick(c,hostActors,"L_GameWorld",t)
    receiver.tick(c,guestActors,"L_GameWorld",t+1)
    receiver.render(t+1)
end
step(0)
assert(guest.x==100 and not guest.CharacterMovement.tick and not guest.bUseControllerRotationYaw)
assert(not path.tick)
assert(host.CharacterMovement.tick and host.bUseControllerRotationYaw)
host.vx=100
for i=1,12 do
    host.x=100+i*11
    step(i*0.11)
end
receiver.render(2.325)
assert(math.abs(guest.x-220.5)<0.1 and guest.CharacterMovement.Velocity.X==100)
assert(receiver.probe():find(id.." at 220.5",1,true))
-- A stale datagram and a packet from another island cannot move an NPC.
local stamp=lastPacket
local priorSeq=receiver.probe():match("^seq=%d+ ")
wire=stamp:gsub("|%d+|([%d.]+)|","|1|%1|")
receiver.tick(c,guestActors,"L_GameWorld",2.45)
assert(receiver.probe():sub(1,#priorSeq)==priorSeq)
host.x=5000
step(1.6)
assert(guest.x==5000)
host.x=5500
sender.tick(c,hostActors,"L_GameWorld",1.8)
wire=wire:gsub("L_GameWorld","L_Volcalidus",1)
receiver.tick(c,guestActors,"L_GameWorld",2.8)
assert(guest.x==5000)
receiver.tick(c,guestActors,"L_GameWorld",6.0)
assert(guest.CharacterMovement.tick and guest.bUseControllerRotationYaw)
assert(path.tick)
-- Streaming back in after silence restores authority from the next baseline.
step(6)
assert(not guest.CharacterMovement.tick and guest.x==5500)
local empty={}
sender.tick(c,empty,"L_GameWorld",6.2)
receiver.tick(c,guestActors,"L_GameWorld",7.2)
assert(guest.CharacterMovement.tick)
step(6.4)
receiver.tick(world(46),empty,"L_Volcalidus",7.6)
assert(guest.CharacterMovement.tick)
receiver.release()
local distant=npc(100000)
c.Pawn=distant
host.x=5600
step(8)
host.x=5611
step(8.11)
assert(guest.x==5611)
receiver.render(9.16)
assert(guest.x==5611)
-- A native optimization task wakes the guest patrol. The host has stopped
-- with movement mode None, while its old physics velocity still says 100.
host.CharacterMovement.MovementMode=0
step(8.4)
assert(guest.CharacterMovement.Velocity.X==0)
guest.x,path.tick,guest.CharacterMovement.tick=7900,true,true
step(9.4)
assert(guest.x==5611 and not path.tick and not guest.CharacterMovement.tick)
guest.x=6400
receiver.render(10.45)
assert(guest.x==5611)
receiver.release()
assert(path.tick and guest.CharacterMovement.tick)
-- Stationary pose-only changes reach the same already-bound actor. No
-- transform changes or restarts of a matching loop are needed.
c.Pawn=nil
local h,g=host.Mesh.anim,guest.Mesh.anim
local prior=poses.sit(host)
h:SetBasePose(lean)
for i=0,3 do step(10.6+i*0.11) end
assert(g.Pose==sit and g["HasPose?"] and g.PoseMode==3 and g.PoseBlendTime==0.5 and g.BasePose==lean)
local calls=g.calls
for i=1,12 do step(11+i*0.11) end
assert(g.calls==calls)
g:UpdatePose(lean,3,0.5)
step(13.4)
assert(g.Pose==sit and g.calls==calls+2)
poses.unsit(host,prior)
h["HasBasePose?"]=false
for i=1,6 do step(13.4+i*0.11) end
assert(not g["HasPose?"] and g.PoseMode==2 and not g["HasBasePose?"])
-- A guest joining mid-action applies a held pose immediately. A stale or
-- malformed appearance cannot select an arbitrary asset.
poses.sit(host)
for i=0,3 do step(14.7+i*0.11) end
receiver.release()
g:UpdatePose(lean,3,0.5)
step(16)
assert(g.Pose==sit and g.PoseMode==3)
poses.apply({npc=guest},"!0")
assert(g.Pose==sit)
receiver.release()
assert(g.Pose==lean and g["HasPose?"])
local validObject=function() return true end
local farPoses=require("../HydroMultiplayer/Scripts/NpcPoses")(function() end,function() end,{IsValid=validObject},"TargetNode")
local observer=npc(25)
observer.Mesh.anim:UpdatePose(sit,3,0.5)
local token,seen=farPoses.capture(observer,nil,nil,1)
observer.Mesh=nil
assert(farPoses.capture(observer,token,seen,1.5)=="10")
assert(farPoses.capture(observer,token,seen,2.5)=="xx")
observer.CharacterMovement.MovementMode=0
observer.CapsuleComponent={IsValid=validObject,GetCollisionEnabled=function() return 0 end}
local node={IsValid=validObject,AnimLoop=lean,
    GetClass=function() return {GetFName=function() return {ToString=function() return "BP_AI_Node_C" end} end} end,
    Capsule={IsValid=validObject,GetCollisionEnabled=function() return 3 end,
        K2_GetComponentLocation=function() return {X=25,Y=0,Z=10} end}}
observer.Controller={IsValid=validObject,IsA=validObject,Blackboard={IsValid=validObject,
    GetValueAsObject=function(_,key) assert(key=="TargetNode"); return node end}}
assert(farPoses.capture(observer,token,seen,3)=="5x")
observer.x=50
assert(farPoses.capture(observer,token,seen,3)=="xx")
observer.CharacterMovement.MovementMode=1
observer.CapsuleComponent.GetCollisionEnabled=function() return 3 end
observer.StaticPose=lean
assert(farPoses.capture(observer,token,seen,3)=="05")
print("NPC native patrol sit, resume, static base pose, idle heartbeat, guest drift, late join and disconnect passed.")
print("NPC baseline, interpolation, velocity, packet validation, teleport, streaming, guest path suppression, independent blueprint drift, distant patrols and release passed.")
