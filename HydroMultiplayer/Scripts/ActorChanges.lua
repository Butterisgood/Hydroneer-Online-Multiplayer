-- Track class additions on the game thread. Consumers still reconcile actors
-- periodically to catch removals and transitions in existing actors.
return function(playing,gameEvents)
    local watched={}
    local empty={}
    local pending=setmetatable({},{__mode="v"})
    local frame=0
    local invalid=StaticFindObject("/Script/Engine.Default__Actor").Owner
    local gameplay=StaticFindObject("/Script/Engine.Default__GameplayStatics")
    local zero,none={X=0,Y=0,Z=0},FName("None")
    local resolver={__index=function(ref,key)
        if key~="actor" then return end
        if ref.dead then return invalid end
        if ref.frame~=frame then
            local actor=ref.weak:Get()
            if not actor or not actor:IsValid() then
                ref.dead=true
                return invalid
            end
            ref.current,ref.frame=actor,frame
        end
        return ref.current
    end}
    _G.HydroAdvanceActorFrame=function() frame=frame+1 end
    local function reference(actor)
        local addr=actor:GetAddress()
        local ref=pending[addr]
        local name=actor:GetFName():ToString()
        if not ref or ref.dead or ref.name~=name then
            -- MakeHitResult stores an engine weak actor handle. UE4SS copies
            -- that handle to Lua, including the serial that detects slot reuse.
            local hit=gameplay:MakeHitResult(false,false,0,0,zero,zero,zero,zero,invalid,actor,invalid,none,0,0,zero,zero)
            ref=setmetatable({name=name,weak=hit.Actor},resolver)
            pending[addr]=ref
        end
        ref.current,ref.frame=actor,frame
        return ref
    end
    _G.HydroActorReference=reference
    _G.HydroForgetActor=function(addr)
        local ref=pending[addr]
        if ref then ref.dead=true; ref.current=nil; pending[addr]=nil end
    end
    local active=gameEvents.hasBeginPlay
    if active then
        gameEvents.onBeginPlay(function(ref)
            if not playing() then return end
            local actor=ref:get()
            if not actor or not actor:IsValid() then return end
            for _,entry in pairs(watched) do
                if entry.class:IsValid() and actor:IsA(entry.class) then
                    entry.revision=entry.revision+1
                    if entry.collect and not entry.overflow then
                        entry.actors=entry.actors or {}
                        if #entry.actors<256 then
                            entry.actors[#entry.actors+1]=reference(actor)
                        else
                            entry.actors,entry.overflow=nil,true
                        end
                    end
                end
            end
        end)
    end
    local function revision(name)
        if not active then return nil end
        local entry=watched[name]
        if not entry or not entry.class:IsValid() then
            local class=FindObject("BlueprintGeneratedClass",name)
            if not class or not class:IsValid() then return nil end
            entry={class=class,revision=0}
            watched[name]=entry
        end
        return entry.revision
    end
    _G.HydroDrainNewActors=function(name)
        if revision(name)==nil then return nil end
        local entry=watched[name]
        entry.collect=true
        local actors,overflow=entry.actors or empty,entry.overflow
        entry.actors,entry.overflow=nil,false
        local resolved={}
        for _,ref in ipairs(actors) do
            local a=ref.actor
            if a and a:IsValid() then resolved[#resolved+1]=a end
        end
        return resolved,overflow
    end
    _G.HydroResetActorTracking=function() watched={} end
    return revision
end
