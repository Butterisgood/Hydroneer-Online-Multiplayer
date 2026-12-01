-- Fixed scenarios invoked by PlayChecks on the game thread in a managed session.
-- Keep Unreal object references for fixture cleanup, independent of a player's items.
local function valid(o) return o and o:IsValid() end
local function name(o) return valid(o) and o:GetFName():ToString() or nil end
local function vector(p) return {x=p.X,y=p.Y,z=p.Z} end
local function rotation(r) return {pitch=r.Pitch,yaw=r.Yaw,roll=r.Roll} end
local function quote(s)
    return '"'..s:gsub('[%z\1-\31\\"]',function(c) return string.format("\\u%04x",c:byte()) end)..'"'
end
local function json(v)
    if type(v)=="string" then return quote(v) end
    if type(v)~="table" then return v==nil and "null" or tostring(v) end
    local rows={}
    if getmetatable(v)=="list" then
        for _,value in ipairs(v) do rows[#rows+1]=json(value) end
        return "["..table.concat(rows,",").."]"
    end
    for k,value in pairs(v) do rows[#rows+1]=quote(k)..":"..json(value) end
    table.sort(rows)
    return "{"..table.concat(rows,",").."}"
end
local function list() return setmetatable({},{__metatable="list"}) end
local function localIndex()
    local byClass,byActor={},{}
    local folder=os.getenv("HYDRONEER_DIAGNOSTICS_DIR")
    local exact=io.open(folder.."/entities.txt","r")
    if exact then
        for line in exact:lines() do
            local id,actor,owner=line:match("^(%d+) (%S+) (%S+)$")
            if id then byActor[actor]={id=tonumber(id),owner=owner} end
        end
        exact:close()
    end
    local file=io.open(folder.."/item-state.txt","r")
    if not file then return byClass,byActor end
    for line in file:lines() do
        local id,class,owner,x,y,z=line:match("^(%d+) (%S+) (%S+) ([-%d.]+) ([-%d.]+) ([-%d.]+)")
        if id then
            local entries=byClass[class] or {}; byClass[class]=entries
            entries[#entries+1]={id=tonumber(id),owner=owner,x=tonumber(x),y=tonumber(y),z=tonumber(z)}
        end
    end
    file:close()
    return byClass,byActor
end
local function match(entries,p)
    local best,second,found=25^2,math.huge,nil
    for _,r in ipairs(entries or {}) do
        local d=(r.x-p.x)^2+(r.y-p.y)^2+(r.z-p.z)^2
        if d<best then second,best,found=best,d,r elseif d<second then second=d end
    end
    if found and second-best>1 then return found end
end
local fixture=rawget(_G,"HydroMineFixture")
if not fixture then fixture={}; rawset(_G,"HydroMineFixture",fixture) end
local function snapshot(c)
    local byClass,byActor=localIndex()
    local system=StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
    local isLive=StaticFindObject("/Script/Engine.KismetSystemLibrary:IsValid")
    local items,belts,byAddress=list(),list(),{}
    local relevant={}
    for label,a in pairs(fixture) do if valid(a) then relevant[a:GetAddress()]=label end end
    local baseBuild=FindObject("BlueprintGeneratedClass","BP_ParentBuild_C")
    local basePipe=FindObject("BlueprintGeneratedClass","BP_ParentPipe_C")
    local baseBelt=FindObject("BlueprintGeneratedClass","BP_ParentConveyor_C")
    local baseResource=FindObject("BlueprintGeneratedClass","BP_ParentResource_C")
    for _,a in ipairs(FindAllOf("BP_ParentItem_C") or {}) do
        if valid(a) and isLive(system,a) and valid(a.RootComponent) and not a:IsActorBeingDestroyed()
            and a.SpawnType==0 and a:GetWorld():GetAddress()==c:GetWorld():GetAddress() then
            local class=a:GetClass():GetFName():ToString()
            local pos=vector(a:K2_GetActorLocation())
            local exact=byActor[name(a)]
            local row=exact or match(byClass[class],pos)
            local label=relevant[a:GetAddress()]
            local isBelt=valid(baseBelt) and a:IsA(baseBelt)
            local isPipe=valid(basePipe) and a:IsA(basePipe)
            if row or label or (valid(baseBuild) and a:IsA(baseBuild) and a["PlacedDown?"]) then
                local info={actor=name(a),class=class,position=pos,rotation=rotation(a:K2_GetActorRotation()),
                    holder=row and row.owner,networkId=row and row.id,idSource=exact and "actor" or (row and "position"),fixture=label,
                    storedBy=name(a.BeingStoredBy),conveyorCount=a.ConveyorCount}
                if valid(baseBuild) and a:IsA(baseBuild) then
                    info.placed=a["PlacedDown?"]; info.locked=a["Locked?"]; info.placing=a["Placing?"]
                    info.hidden=a.bHidden or not a.StaticMesh:IsVisible()
                end
                if isPipe then info.pressure=a.Pressure; info.water=a["Water?"] end
                if valid(baseResource) and a:IsA(baseResource) then info.weight=a.Weight end
                if isBelt then
                    info.pressure=a.BeltPressure;info.speed=a.BeltSpeed;info.hookedTo=name(a.HookedParent)
                    if valid(a.BeltMaterial) then info.surfaceSpeed=a.BeltMaterial:K2_GetScalarParameterValue(FName("SpeedX")) end
                    info.members=list()
                    if class=="BP_ConveyorStraight_C" then
                        info.direction=vector(a.Arrow:GetForwardVector())
                        a.ItemsToMove:ForEach(function(_,ref)
                            local o=ref:get()
                            if valid(o) then info.members[#info.members+1]={actor=name(o),class=o:GetClass():GetFName():ToString()} end
                        end)
                    end
                    belts[#belts+1]=info
                end
                if class=="BP_Bucket_C" or class=="BP_Pan_C" then
                    info.dirt=a.DirtLoads;info.ice=a.IceLoads;info.liquid=a["HasLiquidType?"]
                end
                byAddress[info.actor]=info
                items[#items+1]=info
            end
        end
    end
    for _,belt in ipairs(belts) do
        local parent=byAddress[belt.hookedTo]
        belt.parentId=parent and parent.networkId
        for _,m in ipairs(belt.members) do
            local item=byAddress[m.actor]
            m.networkId=item and item.networkId
        end
    end
    return {seat=os.getenv("HYDRONEER_PLAY_SEAT"),pawn=vector(c.Pawn:K2_GetActorLocation()),
        held=name(c.CarryingItem),world=c:GetWorld():GetFullName(),items=items,belts=belts}
end
local function spawn(c,label,class,pos)
    if valid(fixture[label]) then return fixture[label] end
    local cls=FindObject("BlueprintGeneratedClass",class)
    assert(valid(cls),"The native class is not loaded: "..class)
    local a=c:GetWorld():SpawnActor(cls,pos,{Pitch=0,Yaw=0,Roll=0})
    assert(valid(a),"Spawn failed: "..class)
    fixture[label]=a
    a:ToggleSave(false)
    a:PaidForItem()
    return a
end
local function site(c)
    local w
    for _,o in ipairs(FindAllOf("BP_HydroVoxelWorld_C") or {}) do
        if name(o)=="BP_HydroVoxelWorldEmberCradle" and o:IsCreated() then w=o;break end
    end
    assert(w,"Ember Cradle must be loaded for this fixture")
    local p=w.TOPSOIL:K2_GetComponentLocation()
    return {X=math.floor(p.X/100)*100-300,Y=math.floor(p.Y/100)*100+300,Z=math.floor(p.Z/100)*100+100}
end
local function place(c,label,class,p)
    local a=spawn(c,label,class,{X=p.X,Y=p.Y,Z=p.Z+400})
    if not a["PlacedDown?"] then
        a.RootComponent:SetSimulatePhysics(false)
        if class=="BP_ConveyorStraight_C" then
            -- Build the frame before enabling its cargo sensor. The fixture's
            -- structural mesh must not register on its neighbour as loose cargo.
            a.RootComponent:SetGenerateOverlapEvents(false)
            a.Belt:SetGenerateOverlapEvents(false)
            a:ToggleBeltBoxOverlaps(false)
        end
        a:K2_SetActorLocationAndRotation(p,{Pitch=0,Yaw=0,Roll=0},false,{},true)
        a:ItemIsBuilt(c)
        a:ToggleSave(false)
    end
    return a
end
local function construct(c,elevated)
    local p=site(c)
    if elevated then p.Z=p.Z+1800 end
    if not valid(fixture.pipe1) then
        for _,a in ipairs(FindAllOf("BP_ParentBuild_C") or {}) do
            if valid(a) and a["PlacedDown?"] then
                local pos=a:K2_GetActorLocation()
                if pos.X>=p.X-50 and pos.X<=p.X+150 and math.abs(pos.Y-p.Y)<60 and math.abs(pos.Z-p.Z)<60 then
                    error("The test cells are occupied by "..name(a))
                end
            end
        end
    end
    for i=1,2 do
        local cell={X=p.X+(i-1)*100,Y=p.Y,Z=p.Z}
        place(c,"pipe"..i,"BP_PipeStraightT1_C",cell)
    end
    for i=2,1,-1 do
        local cell={X=p.X+(i-1)*100,Y=p.Y,Z=p.Z}
        place(c,"belt"..i,"BP_ConveyorStraight_C",cell)
    end
    for i=1,2 do fixture["belt"..i]:ToggleBeltBoxOverlaps(true) end
end
local function feed(c)
    local belt=fixture.belt1
    assert(valid(belt),"Place the test rig first")
    local p=belt.Box:K2_GetComponentLocation()
    local cargo=spawn(c,"ore","BP_OreIron_C",{X=p.X,Y=p.Y,Z=p.Z+25})
    cargo.Weight=1;cargo:SetResourceSize()
    cargo:TriggerPhysics(1)
    cargo:K2_SetActorLocation({X=p.X,Y=p.Y,Z=p.Z+25},false,{},true)
    cargo.RootComponent:SetPhysicsLinearVelocity({X=0,Y=0,Z=0},false,FName("None"))
end

-- Exercise the same paid shop copy, hand, preview and confirmation used by a
-- player. The fixture retains only the exact pipe created by this command.
local function shopPipe(command,c)
    assert(c["IsCreativeMode?"],"The shop scenario requires a creative test world")
    if command=="pipebuy" then
        assert(not valid(c.CarryingItem) and not valid(fixture.shopPipe),"Test requires an empty hand and no previous shop pipe")
        for _,stock in ipairs(FindAllOf("BP_PipeStraightT1_C") or {}) do
            if valid(stock) and stock.SpawnType==1 and stock:GetWorld():GetAddress()==c:GetWorld():GetAddress() then
                c["Spawn Store Item"](c,stock)
                local pipe=c.CarryingItem
                assert(valid(pipe) and pipe:GetAddress()~=stock:GetAddress(),"The shop did not hand out a new pipe")
                fixture.shopPipe=pipe
                pipe:PaidForItem()
                pipe:ToggleSave(false)
                return
            end
        end
        error("No straight iron pipe shop display is loaded")
    end
    local pipe=fixture.shopPipe
    assert(valid(pipe),"The original shop pipe is missing")
    if command=="pipegrab" then
        assert(not valid(c.CarryingItem) and pipe["PlacedDown?"],"Expected a placed pipe and an empty hand")
        c:PickUpItem(pipe)
        assert(valid(c.CarryingItem) and c.CarryingItem:GetAddress()==pipe:GetAddress(),"Pickup did not return the original actor")
    elseif command=="pipepreview" or command=="pipeconfirm" then
        assert(valid(c.CarryingItem) and c.CarryingItem:GetAddress()==pipe:GetAddress(),"The shop pipe is not in hand")
        if command=="pipepreview" then
            local pos=site(c)
            pos.Y=pos.Y+(os.getenv("HYDRONEER_PLAY_SEAT")=="A" and 500 or 800)
            c["Game Character"]:K2_TeleportTo({X=pos.X-150,Y=pos.Y,Z=pos.Z+160},{Pitch=0,Yaw=0,Roll=0})
            c:SetControlRotation({Pitch=-45,Yaw=0,Roll=0})
        else
            assert(pipe["Placing?"] and pipe["CanPlace?"],"Preview is not over a valid build cell")
        end
        pipe:LMBDownWhileCarrying(c,c.LastThingLookingAt,c.CrosshairTraceHit.ImpactPoint,{})
        if command=="pipeconfirm" then assert(pipe["PlacedDown?"],"Native confirmation did not place the pipe") end
    elseif command=="pipeclear" then
        assert(not valid(pipe.BeingCarriedBy),"Drop the fixture before cleanup")
        pipe:K2_DestroyActor()
        fixture.shopPipe=nil
    end
end
return function(command,ticket,c,publish)
    local ok,result=pcall(function()
        if command=="pipebuy" or command=="pipegrab" or command=="pipepreview" or command=="pipeconfirm" or command=="pipeclear" then
            shopPipe(command,c)
        elseif command~="inspect" then
            assert(os.getenv("HYDRONEER_PLAY_SEAT")=="A","Only the host owns test fixtures")
            if command=="beltgrab" then
                assert(not valid(c.CarryingItem),"An empty hand is required for the pickup check")
                local p=c["Game Character"]:K2_GetActorLocation()
                local belt=spawn(c,"pickupCheck","BP_ConveyorStraight_C",{X=p.X+120,Y=p.Y,Z=p.Z+20})
                c:PickUpItem(belt)
                assert(valid(c.CarryingItem) and c.CarryingItem:GetAddress()==belt:GetAddress(),"The test conveyor was not picked up")
            elseif command=="beltdrop" then
                local belt=fixture.pickupCheck
                assert(valid(belt) and valid(c.CarryingItem) and c.CarryingItem:GetAddress()==belt:GetAddress(),"The test conveyor must be in hand")
                c:DropItem({})
                assert(not valid(c.CarryingItem),"The test conveyor is still held")
            elseif command=="beltclear" then
                local belt=fixture.pickupCheck
                if valid(belt) and not valid(belt.BeingCarriedBy) then belt:K2_DestroyActor(); fixture.pickupCheck=nil end
            elseif command=="place" then construct(c)
            elseif command=="animplace" then
                assert(os.getenv("HYDRONEER_MENU_TEST")=="1","Use the disposable menu playtest")
                construct(c,true)
            elseif command=="feed" then feed(c)
            elseif command=="pressure" or command=="motor" or command=="motoroff" then
                for i=1,2 do
                    local pipe,belt=fixture["pipe"..i],fixture["belt"..i]
                    assert(valid(pipe) and valid(belt),"Place the rig first")
                    if command=="pressure" then pipe:LiquidIn(pipe["X-Box"],100,1)
                    else
                        -- A controlled supply isolates the belt from the upstream intake.
                        pipe.Pressure=command=="motor" and 100 or 0
                        pipe["Water?"]=command=="motor"
                        belt:GetHookedParentPressure(pipe)
                        if command=="motoroff" then belt:OverrideParentNoWater() end
                        belt:ChangeBeltSpeed()
                    end
                end
            elseif command=="clear" then
                for _,k in ipairs({"ore","belt2","belt1","pipe2","pipe1"}) do
                    local a=fixture[k]; if valid(a) then a:K2_DestroyActor() end; fixture[k]=nil
                end
            else error("Unknown harness operation") end
        end
        return snapshot(c)
    end)
    publish("mine-"..ticket..".json",json(ok and result or {error=tostring(result)}))
end
