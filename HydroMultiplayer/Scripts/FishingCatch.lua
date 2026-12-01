-- BP_Rod resolves a successful reel through AC_ResourceSpawn after a short delay.
-- The guest reports that successful reel. The host's own rod rolls the reward.
return function(seat,actions,tracked,byAddress,publish,playing)
    local installed,closed,pre,post,path
    local pending={}
    local function live(a) return a and a:IsValid() and not a:IsActorBeingDestroyed() end
    local function successful(ctx)
        if closed or not playing() then return end
        local rod=ctx:get()
        local id=byAddress[rod:GetAddress()]
        if id then pending[#pending+1]={id=id,deadline=os.clock()+2} end
    end
    local function tick()
        if not installed or closed then return end
        local fresh=_G.HydroDrainNewActors("BP_CaughtFish_C")
        -- SpawnFish is the successful reel, followed by a 0.12s native delay.
        -- Consume only a new local fish at this rod before publishing the reel.
        -- Replicated fish already have an ID from their synchronous SpawnActor.
        for i=#pending,1,-1 do
            local op=pending[i]
            local rec=tracked[op.id]
            local rod=rec and rec.actor
            local found,best=nil,250^2
            if live(rod) then
                local p=rod.StaticMesh:K2_GetComponentLocation()
                for _,a in ipairs(fresh or {}) do
                    if live(a) and a.SpawnType==0 and not byAddress[a:GetAddress()]
                        and a:GetWorld():GetAddress()==rod:GetWorld():GetAddress() then
                        local q=a:K2_GetActorLocation()
                        local d=(p.X-q.X)^2+(p.Y-q.Y)^2+(p.Z-q.Z)^2
                        if d<best then found,best=a,d end
                    end
                end
            end
            if found then
                found:K2_DestroyActor()
                actions.craft(op.id,0,"catch_fish")
            end
            if found or not live(rod) or os.clock()>op.deadline then table.remove(pending,i) end
        end
    end
    local function register(rec)
        if seat~="B" or installed or rec.class~="BP_Rod_C" then return end
        path=rec.asset..":SpawnFish"
        local ok,a,b=pcall(RegisterHook,path,successful)
        if ok then installed,pre,post=true,a,b else publish("fish-error.txt",tostring(a)) end
    end
    local function perform(id,toolId,peer,heldId,tick,owner)
        owner=owner or "B"
        local rec=tracked[id]
        if toolId~=0 or not rec or rec.class~="BP_Rod_C" or heldId==id then return "unavailable" end
        local rod=rec.actor
        if not live(rod) or not rod["PaidFor?"] or rod.SpawnType~=0 or rod.BeingStoredBy:IsValid() then return "unavailable" end
        -- The native rod can finish its delayed spawn just after the player drops it.
        local justDropped=rec.owner=="-" and rec.lastGuestOwner==owner and rec.lastGuestTick and tick-rec.lastGuestTick<=15
        if rec.owner~=owner and not justDropped then return rec.owner=="-" and "wait" or "unavailable" end
        if not live(peer) then return "wait" end
        local pos=rod.StaticMesh:K2_GetComponentLocation()
        local p=peer:K2_GetActorLocation()
        if (p.X-pos.X)^2+(p.Y-pos.Y)^2+(p.Z-pos.Z)^2>650^2 then return "out_of_reach" end
        -- The normal authoritative item registry discovers the spawned actor.
        -- The existing ordered action stream accepts each sequence only once.
        rod.AC_ResourceSpawn:SpawnFishByLuck(pos,rod.Luck,{})
        return "applied"
    end
    local function release()
        closed=true
        if pre and post and UnregisterHook then pcall(UnregisterHook,path,pre,post) end
    end
    return {register=register,perform=perform,release=release,tick=tick}
end
