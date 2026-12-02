-- Static world interactables obtain their identity from the level's actor
-- name. Host execution uses the game's own lever, counter and inventory logic.
local definitions={
    forge={class="BP_ParentMasterwork_C",part="Lever",ready="Ready?",path="/Game/WorldObj/WorldComposition/BP_ParentMasterwork.BP_ParentMasterwork_C"},
    checkout={class="BP_WorldStore_C",part="BuyButton",ready="ButtonReady?",path="/Game/WorldObj/WorldComposition/BP_WorldStore.BP_WorldStore_C"},
}
local function valid(a) return a and a:IsValid() end
local function same(a,b) return valid(a) and valid(b) and a:GetAddress()==b:GetAddress() end
local function keyFor(a)
    local name=a:GetFName():ToString()
    if #name<=96 and name:match("^[%w_]+$") then return name end
end
return function(seat,actions,publish,playing)
    local records,hooks={},{}
    local controller,nextScan,nextCheck=nil,0,0
    local lastForge,lastStore
    local clock=StaticFindObject("/Script/Engine.Default__GameplayStatics")
    local function hook(verb,def)
        if hooks[verb]~=nil then return hooks[verb] end
        local ok,err=pcall(RegisterHook,def.path..":OverrideMouseClicked",function(ctx,component,pc)
            if not playing() or not same(pc:get(),controller) then return end
            local actor=ctx:get()
            local id=valid(actor) and keyFor(actor)
            local r=id and records[id]
            if r and r.verb==verb and same(actor,r.actor) and same(component:get(),actor[def.part]) then
                actions.station(verb,id)
            end
        end)
        hooks[verb]=ok
        if not ok then publish("world-station-error.txt",verb.." "..tostring(err)) end
        return ok
    end
    local function release(r)
        if seat=="B" and valid(r.actor) then
            if r.ready~=nil then r.actor[r.def.ready]=r.ready end
            if r.input and valid(r.input) then r.input:SetGenerateOverlapEvents(r.overlaps) end
        end
    end
    local function scan(c)
        local current,ambiguous={},{}
        local world=c:GetWorld()
        for verb,def in pairs(definitions) do
            for _,a in ipairs(FindAllOf(def.class) or {}) do
                if valid(a) and not a:IsActorBeingDestroyed() and a:GetFullName():find(":PersistentLevel.",1,true) then
                    local level=a:GetOuter()
                    local key=valid(level) and same(level.OwningWorld,world) and keyFor(a)
                    if key and current[key] then current[key],ambiguous[key]=nil,true
                    elseif key and not ambiguous[key] then
                        local old=records[key]
                        if old and same(a,old.actor) then current[key]=old
                        elseif seat=="A" or hook(verb,def) then
                            local ref=_G.HydroActorReference(a)
                            current[key]=setmetatable({def=def,verb=verb},{__index=function(_,k)
                                if k=="actor" then return ref.actor end
                            end})
                        end
                    end
                end
            end
        end
        for key,r in pairs(records) do if current[key]~=r then release(r) end end
        records=current
    end
    local function tick(c)
        controller=c
        local now=clock:GetRealTimeSeconds(c)
        if now>=nextCheck then
            nextCheck=now+0.25
            local revision=_G.HydroActorRevision
            local forge=revision and revision(definitions.forge.class)
            local store=revision and revision(definitions.checkout.class)
            if now>=nextScan or forge~=lastForge or store~=lastStore then
                scan(c)
                nextScan=now+(forge and store and 24 or 4)
                lastForge,lastStore=forge,store
            end
        end
        if seat=="B" then
            for _,r in pairs(records) do
                local a=r.actor
                if valid(a) then
                    if r.ready==nil then r.ready=a[r.def.ready] end
                    if a[r.def.ready] then a[r.def.ready]=false end
                    local class=r.verb=="forge" and a:GetClass():GetFName():ToString()
                    if class=="BP_IcehelmMasterwork_C" or class=="BP_VolcalidusMasterwork_C" then
                        local input=a.CrucibleCollision
                        if valid(input) then
                            if not r.input then r.input,r.overlaps=input,input:GetGenerateOverlapEvents() end
                            if input:GetGenerateOverlapEvents() then input:SetGenerateOverlapEvents(false) end
                        end
                    end
                end
            end
        end
    end
    local function perform(verb,key,c,peer)
        local r=records[key]
        local a=r and r.actor
        if not definitions[verb] then return "unavailable" end
        if not r then return "wait" end
        if r.verb~=verb or not valid(a) or a:IsActorBeingDestroyed() then return "unavailable" end
        if not valid(peer) then return "wait" end
        local component=a[r.def.part]
        if not valid(component) then return "unavailable" end
        local p,q=peer:K2_GetActorLocation(),component:K2_GetComponentLocation()
        if (p.X-q.X)^2+(p.Y-q.Y)^2+(p.Z-q.Z)^2>650^2 then return "out_of_reach" end
        if not a[r.def.ready] then return "not_ready" end
        a:OverrideMouseClicked(component,c)
        return "applied"
    end
    return {tick=tick,perform=perform,release=function()
        for _,r in pairs(records) do release(r) end
        records,controller={},nil
    end}
end
