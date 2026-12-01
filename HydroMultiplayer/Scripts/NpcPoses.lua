-- BTT_WaitAtNode uses UpdatePose(Node.AnimLoop, 3, 0.5), then clears it
-- with mode 2 when leaving. Static NPCs use SetBasePose independently.
local function valid(obj) return obj and obj:IsValid() end
local paths,codes={},{}
local function sequence(code,dir,name)
    local path="/Game/Joe_Characters/Animations/"..dir.."/"..name.."."..name
    paths[code],codes["AnimSequence "..path]=path,code
end
for i=1,3 do sequence(tostring(i),"NPC","NPC_Sitting0"..i) end
for i=1,4 do sequence(tostring(i+3),"NPC","NPC_Leaning0"..i) end
sequence("8","NPC","NPC_Talking")
sequence("9","Idle","Anim_Sit_Idle")
sequence("a","NPC","NPC_Inspect")
sequence("b","NPC","Action_InspectCrate")
sequence("c","NPC","NPC_EatSoup")
sequence("d","BasePoses","ALS_CLF_Pose")
sequence("e","BasePoses","ALS_N_Pose")

local function instance(n)
    local mesh=n.Mesh
    if not valid(mesh) or mesh:GetAnimationMode()~=0 then return end
    local a=mesh:GetAnimInstance()
    if valid(a) and a:GetClass():GetFName():ToString()=="ABP_HydroGuy_C" then return a end
end
local function assetCode(enabled,obj)
    if not enabled then return "0" end
    return valid(obj) and codes[obj:GetFullName()] or "x"
end
local function read(a)
    local pose,base="0","0"
    if a["HasPose?"] then pose=a.PoseMode==3 and assetCode(true,a.Pose) or "x" end
    if a["HasBasePose?"] then base=assetCode(true,a.BasePose) end
    return pose..base
end
return function(findObject,loadAsset,aiClass,targetKey)
    local function occupiedNodePose(n)
        local capsule=n.CapsuleComponent
        if not valid(capsule) then return end
        -- The native wait task disables the NPC capsule/movement on entry
        -- and restores both on exit. A blackboard destination by itself can
        -- also be a node the NPC is still walking towards.
        if n.CharacterMovement.MovementMode~=0 and capsule:GetCollisionEnabled()~=0 then return "0" end
        if n.CharacterMovement.MovementMode~=0 or capsule:GetCollisionEnabled()~=0 then return end
        local controller=n.Controller
        if not valid(aiClass) or not valid(controller) or not controller:IsA(aiClass) then return end
        local board=controller.Blackboard
        local node=valid(board) and board:GetValueAsObject(targetKey)
        if not valid(node) or node:GetClass():GetFName():ToString()~="BP_AI_Node_C" then return end
        local seat=node.Capsule
        if not valid(seat) or seat:GetCollisionEnabled()==0 or not valid(node.AnimLoop) then return end
        local p,q=n:K2_GetActorLocation(),seat:K2_GetComponentLocation()
        if (p.X-q.X)^2+(p.Y-q.Y)^2+(p.Z-q.Z)^2<=4 then return assetCode(true,node.AnimLoop) end
    end
    local function resolve(code)
        local path=paths[code]
        if not path then return end
        local obj=findObject(path)
        if not valid(obj) then obj=loadAsset(path) end
        if valid(obj) and obj:GetFullName()=="AnimSequence "..path then return obj end
    end
    local function set(a,base,obj,mode,blend)
        if base then
            if valid(obj) then a:SetBasePose(obj) else a["HasBasePose?"]=false end
        elseif valid(obj) then
            a:UpdatePose(obj,mode,blend)
        else
            a:ClearPose()
            a["HasPose?"],a.PoseMode,a.PoseBlendTime=false,mode,blend
        end
    end
    local function native(a,base)
        if base then return {obj=a["HasBasePose?"] and a.BasePose} end
        return {obj=a["HasPose?"] and a.Pose,mode=a.PoseMode,blend=a.PoseBlendTime}
    end
    local function restore(a,s,slot,base,actual)
        local prior=s[slot]
        if prior and actual==prior.applied then set(a,base,prior.obj,prior.mode,prior.blend) end
        s[slot]=nil
    end
    local function match(a,s,slot,base,actual,target)
        if target=="x" then
            restore(a,s,slot,base,actual)
        elseif actual~=target then
            -- Preserve an unrelated item/quest pose when there is no patrol pose.
            if target=="0" and actual=="x" then return end
            local obj=resolve(target)
            if target~="0" and not obj then return end
            local prior=s[slot]
            if not prior or actual~=prior.applied then prior=native(a,base); s[slot]=prior end
            set(a,base,obj,target=="0" and 2 or 3,0.5)
            prior.applied=target
        end
    end
    local api={}
    function api.capture(n,old,lastSeen,now)
        local a=instance(n)
        if a then return read(a),now end
        -- Near/far optimization normally only changes tick intervals. During
        -- mesh reconstruction keep the last observation briefly, or use the
        -- confirmed native wait/static state if the mesh stays unavailable.
        local grace=lastSeen and now-lastSeen<=1 and old or "xx"
        local base=grace:sub(2,2)
        if not valid(n.BehaviorTree) and valid(n.StaticPose) then base=assetCode(true,n.StaticPose) end
        return (occupiedNodePose(n) or grace:sub(1,1))..base,lastSeen
    end
    function api.apply(s,token)
        if not token or #token~=2 then return end
        local pose,base=token:sub(1,1),token:sub(2,2)
        if not (pose=="0" or pose=="x" or paths[pose]) or not (base=="0" or base=="x" or paths[base]) then return end
        local a=instance(s.npc)
        if not a then return end
        if s.animAddress~=a:GetAddress() then
            s.animAddress,s.priorPose,s.priorBase=a:GetAddress(),nil,nil
        end
        local actual=read(a)
        match(a,s,"priorPose",false,actual:sub(1,1),pose)
        match(a,s,"priorBase",true,actual:sub(2,2),base)
    end
    function api.release(s)
        if not (s.priorPose or s.priorBase) or not valid(s.npc) then return end
        local a=instance(s.npc)
        if not a or a:GetAddress()~=s.animAddress then return end
        local actual=read(a)
        restore(a,s,"priorPose",false,actual:sub(1,1))
        restore(a,s,"priorBase",true,actual:sub(2,2))
    end
    function api.describe(n)
        local a=instance(n)
        if not a then return "pose=- mode=-1 base=-" end
        local function label(enabled,obj)
            return enabled and valid(obj) and obj:GetFName():ToString() or "-"
        end
        return string.format("pose=%s mode=%d base=%s",label(a["HasPose?"],a.Pose),a.PoseMode,label(a["HasBasePose?"],a.BasePose))
    end
    function api.sit(n)
        local a=assert(instance(n),"NPC animation blueprint is inactive")
        local prior=native(a,false)
        local obj=assert(resolve("1"),"NPC_Sitting01 unavailable")
        set(a,false,obj,3,0.5)
        return prior
    end
    function api.unsit(n,prior)
        local a=assert(instance(n),"NPC animation blueprint is inactive")
        if read(a):sub(1,1)=="1" then
            set(a,false,prior.obj,valid(prior.obj) and prior.mode or 2,valid(prior.obj) and prior.blend or 0.5)
        end
    end
    return api
end
