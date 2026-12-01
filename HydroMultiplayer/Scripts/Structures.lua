-- Replicate a committed BP_ParentBuild placement on the existing item actor.
-- A local placement ghost is deliberately not a committed build.
return function(seat)
    local buildClass,hookClass
    local classes={}
    local none=FName("None")
    -- UE4SS 3.0.1 represents an empty UObject property with a null wrapper.
    -- The native Actor class default has no owner.
    local nullObject=StaticFindObject("/Script/Engine.Default__Actor").Owner
    local function valid(o) return o and o:IsValid() end

    local function kind(rec)
        local k=classes[rec.class]
        if k then return k end
        if not valid(buildClass) then buildClass=FindObject("BlueprintGeneratedClass","BP_ParentBuild_C") end
        if not valid(hookClass) then hookClass=FindObject("BlueprintGeneratedClass","BP_ParentHook_C") end
        if not valid(buildClass) then return "item" end
        if not rec.actor:IsA(buildClass) then k="item"
        elseif not valid(hookClass) then return "build"
        elseif rec.actor:IsA(hookClass) then k="hook"
        else k="build" end
        classes[rec.class]=k
        return k
    end
    local function isBuild(rec) return kind(rec)~="item" end
    local function isPlaced(rec)
        if isBuild(rec) and rec.actor["PlacedDown?"] then return true end
        rec.placedPose=nil
        return false
    end
    local function parent(rec)
        if kind(rec)=="hook" then
            local p=rec.actor.HookedParent
            if valid(p) then return p end
        end
    end
    local function variant(rec)
        if rec.class=="BP_BuildFunctionless_C" then return rec.actor.ItemName end
        if rec.class=="BP_Rod_C" then return rec.actor.Type end
        return -1
    end
    local function applyVariant(rec,n)
        -- E_Functionless defines entries 0..103 in this build.
        if rec.class=="BP_BuildFunctionless_C" and type(n)=="number" and n%1==0 and n>=0 and n<104
            and rec.actor.ItemName~=n then
            rec.actor.ItemName=n
            rec.actor:InitFunctionless()
        elseif rec.class=="BP_Rod_C" and type(n)=="number" and n%1==0 and n>=0 and n<=7 and rec.actor.Type~=n then
            rec.actor.Type=n
            rec.actor:SetUpRod()
        end
    end
    local function samePose(a,b)
        if not a then return false end
        for i=1,6 do if a[i]~=b[i] then return false end end
        return true
    end
    local function matchesLoadedPose(a,pose)
        local p=a:K2_GetActorLocation()
        if math.abs(p.X-pose[1])>0.01 or math.abs(p.Y-pose[2])>0.01 or math.abs(p.Z-pose[3])>0.01 then return false end
        local r=a:K2_GetActorRotation()
        return math.abs((r.Pitch-pose[4]+180)%360-180)<=0.01 and math.abs((r.Yaw-pose[5]+180)%360-180)<=0.01
            and math.abs((r.Roll-pose[6]+180)%360-180)<=0.01
    end
    local function detachHook(a)
        if valid(a.HookedParent) then
            a["Unhook from Parent"](a)
            a:K2_DetachFromActor(1,1,1)
        end
    end
    local function mirrorParent(a,p)
        local old=a.HookedParent
        if valid(p) and valid(old) and old:GetAddress()==p:GetAddress() then return end
        detachHook(a)
        if valid(p) then
            -- AttachPart also invokes OverridePartHooked, which starts machinery.
            -- Only the host executes those gameplay callbacks.
            a:K2_AttachToActor(p,none,1,1,1,false)
            a.HookedParent=p
        end
    end
    local function canPlace(rec,pose,peerPawn)
        if seat~="A" or not valid(peerPawn) or not isBuild(rec) then return false end
        local a=rec.actor
        if a["PlacedDown?"] or valid(a.BeingCarriedBy) then return false end
        local oldPosition=a:K2_GetActorLocation()
        local oldRotation=a:K2_GetActorRotation()
        local collided=a:GetActorEnableCollision()
        -- The game's underground test traces from the holder's camera. Remote
        -- held items only have an interpolated transform on the host, so provide
        -- the actual peer pawn for the duration of the native spatial queries.
        a.BeingCarriedBy=peerPawn
        local result={}
        local ok,err=pcall(function()
            a:K2_SetActorLocationAndRotation({X=pose[1],Y=pose[2],Z=pose[3]},
                {Pitch=pose[4],Yaw=pose[5],Roll=pose[6]},false,{},true)
            a:SetActorEnableCollision(true)
            a:CheckCanPlace(result)
        end)
        a:SetActorEnableCollision(collided)
        a:K2_SetActorLocationAndRotation(oldPosition,oldRotation,false,{},true)
        a.BeingCarriedBy=nullObject
        if not ok then error(err) end
        return result.Result==true
    end
    local function apply(c,rec,placed,pose,parentRec)
        local k=kind(rec)
        if k=="item" then return false end
        local a=rec.actor
        local wasPlaced=a["PlacedDown?"]
        if not placed then
            rec.placedPose=nil
            if wasPlaced then
                if seat=="A" then a:OverridePickedup() end
                if k=="hook" then detachHook(a) end
                a["PlacedDown?"]=false
                a["Locked?"]=false
                a.RootComponent:SetMobility(2)
            end
            return false
        end
        -- Most buildings on a shared starting save are already built at this
        -- exact transform. Avoid waking or re-registering their components.
        if seat=="B" and wasPlaced and not rec.placedPose and not rec.spawned and matchesLoadedPose(a,pose) then
            rec.placedPose=pose
        end
        if not wasPlaced or not samePose(rec.placedPose,pose) then
            if seat=="A" and wasPlaced and rec.placedPose then a:OverridePickedup() end
            local mesh=a.RootComponent
            if mesh.Mobility~=2 then mesh:SetMobility(2) end
            mesh:SetSimulatePhysics(false)
            a:K2_SetActorLocationAndRotation({X=pose[1],Y=pose[2],Z=pose[3]},
                {Pitch=pose[4],Yaw=pose[5],Roll=pose[6]},false,{},true)
            -- ItemIsBuilt(validController) overwrites that controller's PlacingItem
            -- and calls PlaceDownItem. Its null-controller branch restores the
            -- mesh, collision profile and placement flags without touching a hand.
            if not wasPlaced or not a["PlacedDown?"] then
                a:ItemIsBuilt(nullObject)
                if seat=="A" then
                    -- LoadCompleted uses this same null-character callback. Pipes
                    -- find water links and hooks trace and validate their parents.
                    a:OverridePlacedDown(nullObject)
                end
            end
            a:SetActorEnableCollision(true)
            a:SetActorHiddenInGame(false)
            rec.placedPose=pose
        end
        if seat=="B" and k=="hook" then mirrorParent(a,parentRec and parentRec.actor) end
        return true
    end
    return {isBuild=isBuild,isPlaced=isPlaced,parent=parent,variant=variant,applyVariant=applyVariant,
        canPlace=canPlace,apply=apply}
end
