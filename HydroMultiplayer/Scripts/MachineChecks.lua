-- Feed a real dirt actor through the collision surface of the same harvester
-- in an isolated playtest pair. The QA does not invoke its overlap delegate.
local function live(a)
    return a and a:IsValid() and not a:IsActorBeingDestroyed()
end
local function dist(p,q)
    return (p.X-q.X)^2+(p.Y-q.Y)^2+(p.Z-q.Z)^2
end
local function name(a) return a:GetFName():ToString() end
local function each(class,c,visit)
    local world=c:GetWorld():GetAddress()
    for _,a in ipairs(FindAllOf(class) or {}) do
        if live(a) and a:GetWorld():IsValid() and a:GetWorld():GetAddress()==world then visit(a) end
    end
end
local function site(c)
    local pos
    each("BP_HydroVoxelWorld_C",c,function(plot)
        if name(plot)=="BP_HydroVoxelWorldEmberCradle" and plot:IsCreated() then
            local p=plot.TOPSOIL:K2_GetComponentLocation()
            pos={X=math.floor(p.X/100)*100-300,Y=math.floor(p.Y/100)*100+700,Z=math.floor(p.Z/100)*100+450}
        end
    end)
    return assert(pos,"Ember Cradle must be loaded")
end
local function machine(c,pos)
    local found
    each("BP_HarvesterT1_C",c,function(a)
        if a["PlacedDown?"] and dist(pos,a:K2_GetActorLocation())<20^2 then
            assert(not found,"Multiple harvesters occupy the test cell")
            found=a
        end
    end)
    return found
end
local function spawn(c,class,pos)
    local cls=FindObject("BlueprintGeneratedClass",class)
    assert(cls and cls:IsValid(),"Missing fixture class "..class)
    local a=c:GetWorld():SpawnActor(cls,pos,{Pitch=0,Yaw=0,Roll=0})
    assert(live(a),"Unable to spawn fixture "..class)
    a:PaidForItem()
    a:ToggleSave(false)
    return a
end
local function nearbyOutputs(c,pos)
    local list={}
    each("BP_ParentRawResource_C",c,function(a)
        if a.SpawnType~=2 and dist(a:K2_GetActorLocation(),pos)<800^2 then list[name(a)]=a end
    end)
    return list
end
local function run(command,c)
    if command:match("^party") then
        assert(os.getenv("HYDRONEER_MENU_TEST")=="1","Use a disposable party playtest")
        local pawn=c["Game Character"]
        local offsets={partyone=0,partytwo=200,partythree=400,partystep=650,partyreturn=275}
        if offsets[command] then
            local p=site(c)
            pawn:K2_SetActorLocation({X=p.X+850,Y=p.Y+offsets[command],Z=p.Z-330},false,{},true)
        end
        local function point(a)
            local p=a:K2_GetActorLocation()
            return string.format("%.1f,%.1f,%.1f",p.X,p.Y,p.Z)
        end
        local avatars={}
        each("BP_Character_HydroGuy_C",c,function(other)
            if name(other):match("_C_%d+$") and other:GetClass():GetFName():ToString()=="BP_Character_HydroGuy_C"
                and other:GetAddress()~=pawn:GetAddress() and not other.Controller:IsValid() and not other.bHidden then
                avatars[#avatars+1]=point(other)
            end
        end)
        return {position=point(pawn),avatars=table.concat(avatars," "),
            held=live(c.CarryingItem) and name(c.CarryingItem) or "-"}
    end
    if command:match("^soup") then
        return dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/SoupChecks.lua")(command,c,site,each,spawn)
    end
    if command=="feedsetup" or command=="feedpickup" or command=="feedrelease" or command=="feedstatus" then
        return dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/SmelterFeedChecks.lua")(command,c,site,each,spawn)
    end
    if command:match("^cutqa") then
        return dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/CuttingChecks.lua")(command,c,site,each,spawn)
    end
    if command:match("^anvil") then
        return dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/AnvilChecks.lua")(command,c,site,each,spawn)
    end
    if command:match("^cast") then
        return dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/CastingChecks.lua")(command,c,site,each,spawn)
    end
    local host=os.getenv("HYDRONEER_PLAY_SEAT")=="A"
    local id=c:GetWorld():GetAddress()
    local s=_G.HydroMachineCheck
    if not s or s.world~=id then
        s={world=id,outputs={}}
        _G.HydroMachineCheck=s
    end
    local pos=site(c)
    if command:match("^fish") then
        return dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/FishingChecks.lua")(command,c,pos,host,s,each,spawn)
    end
    if command:match("^ram") then
        return dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/DrillChecks.lua")(command,c,pos,host,s,each,spawn)
    end
    if command:match("^iron") then
        return dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/IronHarvesterChecks.lua")(command,c,pos,host,s,each,spawn,machine,nearbyOutputs)
    end
    if command=="clear" then
        each("BP_DirtResource_C",c,function(a)
            if name(a)==s.probe then a:K2_DestroyActor() end
        end)
        if host then
            each("BP_ParentRawResource_C",c,function(a)
                if s.outputs[name(a)] and not a.BeingCarriedBy:IsValid() and not a.BeingStoredBy:IsValid() then a:K2_DestroyActor() end
            end)
            each("BP_HarvesterT1_C",c,function(a)
                if name(a)==s.rig then a:K2_DestroyActor() end
            end)
        end
        _G.HydroMachineCheck=nil
        return {cleared=true}
    end
    local a=machine(c,pos)
    if command=="rig" then
        assert(host,"Create the fixture on the host")
        if not a then
            each("BP_ParentBuild_C",c,function(b)
                assert(not b["PlacedDown?"] or dist(pos,b:K2_GetActorLocation())>200^2,"Machine test cell is occupied")
            end)
            a=spawn(c,"BP_HarvesterT1_C",pos)
            s.rig=name(a)
            a.RootComponent:SetSimulatePhysics(false)
            a:ItemIsBuilt(c)
            a:ToggleSave(false)
        else assert(name(a)==s.rig,"Existing player harvester in test cell") end
    end
    if not a then return {found=false} end
    local sensor=a.Harvesting
    if command=="feed" then
        assert(not s.probe,"Clear the previous test first")
        -- Isolate intake authority from testing a separate pressure network.
        a["Water?"]=true
        a.AC_Durability.Durability=100
        a:ToggleHarvester(true)
        sensor:SetCollisionEnabled(1)
        local q=sensor:K2_GetComponentLocation()
        local d=spawn(c,"BP_DirtResource_C",{X=q.X,Y=q.Y,Z=q.Z+500})
        d.Weight=1
        d.DirtQuality=1
        d:SetResourceSize()
        s.probe=name(d)
        -- This one local probe per seat should not enter loose-item discovery.
        -- Neither the harvester overlap nor its resource roll tests SpawnType.
        d.SpawnType=2
        local root=d.RootComponent
        root:SetSimulatePhysics(false)
        root:SetCollisionEnabled(1)
        root:SetGenerateOverlapEvents(true)
        root:SetCollisionResponseToChannel(sensor:GetCollisionObjectType(),1)
        d:SetActorEnableCollision(true)
        local out=a.SpawnLocation:K2_GetComponentLocation()
        local prior=nearbyOutputs(c,out)
        d:K2_SetActorLocation({X=q.X,Y=q.Y,Z=q.Z},false,{},true)
        for label,output in pairs(nearbyOutputs(c,out)) do
            if not prior[label] then
                s.outputs[label]=true
                output:ToggleSave(false)
            end
        end
    end
    local survives=false
    each("BP_DirtResource_C",c,function(d) if name(d)==s.probe then survives=true end end)
    local outputs=0
    for _ in pairs(s.outputs) do outputs=outputs+1 end
    return {found=true,placed=a["PlacedDown?"],overlaps=sensor:GetGenerateOverlapEvents(),fed=s.probe~=nil,
        probeAlive=survives,localOutputs=outputs,collision=sensor:GetCollisionEnabled(),powered=a["Water?"]}
end
return function(command,ticket,c,publish)
    if not ticket or #ticket~=32 or not ticket:match("^%x+$") then return end
    local ok,data=pcall(run,command,c)
    local parts={}
    if ok then
        for k,v in pairs(data) do
            if type(v)=="string" then v='"'..v:gsub('\\','\\\\'):gsub('"','\\"')..'"' end
            parts[#parts+1]='"'..k..'":'..tostring(v)
        end
    else
        local message=tostring(data):gsub("\\","\\\\"):gsub('"','\\"'):gsub("[\r\n]"," ")
        parts[1]='"error":"'..message..'"'
    end
    publish("machine-"..ticket..".json","{"..table.concat(parts,",").."}")
end
