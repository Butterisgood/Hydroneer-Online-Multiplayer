-- One-time local playtest upgrade for a pair already running the item replicator.
-- Retain item identities, pending packets and carry state in the same Lua VM.
-- Only the named state cells of the mod's own Lua closures are transferable.
local function cells(root,file)
    local found,seen={},{}
    local function visit(fn)
        if type(fn)~="function" or seen[fn] or not debug.getinfo(fn,"S").source:match("[/\\]"..file.."%.lua$") then return end
        seen[fn]=true
        for i=1,160 do
            local k,v=debug.getupvalue(fn,i)
            if not k then break end
            found[k]=found[k] or {}
            table.insert(found[k],{fn=fn,index=i,value=v})
            visit(v)
        end
    end
    if type(root)=="table" then for _,fn in pairs(root) do visit(fn) end else visit(root) end
    return found
end
local function get(map,key)
    return assert(map[key],"Missing mod state "..key)[1].value
end
local function set(map,key,value)
    for _,slot in ipairs(assert(map[key],"Unsupported mod state "..key)) do
        assert(debug.setupvalue(slot.fn,slot.index,value)==key)
    end
end
local function copy(old,new,names)
    for name in names:gmatch("%w+") do set(new,name,get(old,name)) end
end
local function direct(fn,key)
    for i=1,160 do
        local name,value=debug.getupvalue(fn,i)
        if name==key then return value,i end
        if not name then return end
    end
end
return function(c,publish,mode)
    local scripts=os.getenv("HYDRONEER_MOD_SCRIPTS")
    local update
    for level=2,24 do
        local f=debug.getinfo(level,"Sf")
        if not f then break end
        if f.source:match("[/\\]main%.lua$") and direct(f.func,"items") then update=f.func; break end
    end
    assert(update,"No active multiplayer item loop")
    local before,itemCell=direct(update,"items")
    local disconnect=assert(direct(update,"disconnect"))
    local oldRelease,releaseCell=direct(disconnect,"releaseItems")
    assert(oldRelease and releaseCell and itemCell,"Unrecognized item lifecycle")
    local old=cells(before,"LooseItems")
    if mode=="status" or mode=="audit" then
        local contents=dofile(scripts.."/ItemContents.lua")
        local count,rows=0,{}
        for id,r in pairs(get(old,"tracked")) do
            count=count+1
            if (r.class=="BP_Crucible_C" or r.class=="BP_Smelter_C") and r.actor:IsValid() then
                rows[#rows+1]=id.." "..r.class.." "..contents.read(r.actor,r.class)
            end
        end
        local candidates=get(old,"candidateByAddress")
        for _,r in pairs(candidates) do
            if r.class:match("^BP_Bar%w+_C$") and r.actor:IsValid() and r.actor.SpawnType==0
                and r.actor["PaidFor?"] and not r.actor:IsActorBeingDestroyed() then
                rows[#rows+1]="unassigned "..r.name.." "..r.actor.Weight
            end
        end
        if mode=="audit" then
            local ids=get(old,"byAddress")
            for _,actor in ipairs(FindAllOf("BP_ParentBar_C") or {}) do
                if actor:IsValid() and actor.SpawnType==0 and actor["PaidFor?"] and not actor:IsActorBeingDestroyed()
                    and actor:GetWorld():IsValid() and actor:GetWorld():GetAddress()==c:GetWorld():GetAddress() then
                    rows[#rows+1]=string.format("bar %s %s %.9g id=%d",actor:GetFName():ToString(),
                        actor:GetClass():GetFName():ToString(),actor.Weight,ids[actor:GetAddress()] or 0)
                end
            end
        end
        table.sort(rows)
        return (old.craft and "installed" or "previous").." "..count.."\n"..table.concat(rows,"\n")
    end
    if old.craft then return "installed" end
    local seat=get(old,"seat")
    local playing=assert(direct(update,"playing"))
    assert(playing() and (seat=="A" or seat=="B"),"No connected game")
    local take,mailbox=get(old,"take"),os.getenv("HYDRONEER_DIAGNOSTICS_DIR")
    local contents=dofile(scripts.."/ItemContents.lua")
    local currentPerf=_G.HydroItemPerf
    -- An older live session already forwards ReceiveDestroyed to the same
    -- tracked actor tables. Keep its original registration on that path.
    local events=direct(disconnect,"gameEvents") or {onDestroyed=function() end}
    local nextItems,nextRelease=dofile(scripts.."/LooseItems.lua")(seat,mailbox,take,publish,contents,playing,events)
    _G.HydroItemPerf=currentPerf
    local fresh=cells(nextItems,"LooseItems")
    copy(old,fresh,[[tracked byAddress candidates nextId tick version lastIncoming lastHeld intentVersion
        releases acquisitions pendingActors acquireSerial acquireAck structures resourceBase rawBase priorRaw
        candidateByAddress proxyOwners census censusIndex nextCensus initialized previousCensus guestBuckets
        cargo deniedHeld]])
    local oldActions,actions=get(old,"actions"),get(fresh,"actions")
    local nextActions=cells(actions,"ContainerActions")
    copy(cells(oldActions,"ContainerActions"),nextActions,"queue serial watch")
    set(nextActions,"tracked",get(old,"tracked"))
    actions.ack=oldActions.ack
    local craft=get(fresh,"craft")
    copy(old,cells(craft,"CraftActions"),"tracked byAddress")
    -- A release closure captures the same cells as the tick function. Cargo's
    -- existing frame callback still points at the original interpolation state.
    assert(direct(nextRelease,"tracked")==get(old,"tracked"))
    if mode=="inspect" then return "ready" end
    _G.HydroItemPerf=get(fresh,"perf")
    assert(debug.setupvalue(update,itemCell,nextItems)=="items")
    assert(debug.setupvalue(disconnect,releaseCell,nextRelease)=="releaseItems")
    local previous=get(old,"contents")
    for name,fn in pairs(contents) do previous[name]=fn end
    for _,r in pairs(get(old,"tracked")) do
        local standard="/Game/WorldObj/Items/Resources/"..r.class:sub(1,-3).."."..r.class
        r.wireAsset=r.resource and r.asset==standard and "R" or r.asset
        if contents.hostOnly(r.class) then r.restingPose,r.staticPose,r.mirrorRow=nil,nil,nil end
        if seat=="B" and r.actor:IsValid() then craft.guard(r) end
    end
    if seat=="B" then craft.tick(c) end
    return "installed"
end
