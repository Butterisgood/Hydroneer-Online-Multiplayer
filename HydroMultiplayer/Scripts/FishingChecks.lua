-- A disposable host-created rod. All inputs use the local game controller.
return function(command,c,p,host,s,each,spawn)
    assert(os.getenv("HYDRONEER_MENU_TEST")=="1","Use the isolated two-client menu test")
    local point={X=p.X+1000,Y=p.Y,Z=p.Z-245}
    local function valid(a) return a and a:IsValid() end
    local function name(a) return valid(a) and a:GetFName():ToString() or "-" end
    local function distance(a,b) return math.sqrt((a.X-b.X)^2+(a.Y-b.Y)^2+(a.Z-b.Z)^2) end
    local ids={}
    local file=io.open(os.getenv("HYDRONEER_DIAGNOSTICS_DIR").."/entities.txt","r")
    if file then
        for line in file:lines() do
            local id,label,owner=line:match("^(%d+) (%S+) (%S+)$")
            if id then ids[label]={id=id,owner=owner} end
        end
        file:close()
    end
    local rod,prop
    each("BP_Rod_C",c,function(a)
        if a.SpawnType==0 and (name(a)==s.qaFishingRod or (s.qaRodId and ids[name(a)] and ids[name(a)].id==s.qaRodId) or
            (not s.qaFishingRod and distance(a:K2_GetActorLocation(),point)<35)) then rod=a end
        if a.SpawnType==2 and not a.bHidden and valid(a:GetAttachParentActor())
            and a:GetAttachParentActor():GetClass():GetFName():ToString()=="BP_Character_HydroGuy_C" then prop=a end
    end)
    if command=="fishsetup" then
        assert(host and not rod,"Expected one free host fixture cell")
        rod=spawn(c,"BP_Rod_C",point)
        rod.RootComponent:SetSimulatePhysics(false)
    end
    if rod then
        s.qaFishingRod=name(rod)
        if ids[s.qaFishingRod] then s.qaRodId=ids[s.qaFishingRod].id end
    end
    local held=c.CarryingItem
    if command=="fishnear" then
        c["Game Character"]:K2_SetActorLocation({X=point.X-130,Y=point.Y+(host and -40 or 40),Z=point.Z+35},false,{},true)
        c:SetControlRotation({Pitch=10,Yaw=0,Roll=0})
    elseif command=="fishpickrod" then
        assert(rod and not valid(held),"Need a free hand and the shared test rod")
        c:PickUpItem(rod)
    elseif command=="fishdrop" then
        assert(valid(held),"Nothing to drop")
        c:SetControlRotation({Pitch=5,Yaw=180,Roll=0})
        local result={}
        c:DropItem(result)
        assert(result.TrueDrop,"Drop was obstructed")
    elseif command=="fishcast" or command=="fishreel" then
        assert(rod and name(held)==name(rod),"Test rod must be in the local hand")
        local key={KeyName=FName("LeftMouseButton")}
        c:InpActEvt_LMB_K2Node_InputActionEvent_5(key)
        c:InpActEvt_LMB_K2Node_InputActionEvent_6(key)
    elseif command=="fishsettle" then
        assert(rod and name(held)==name(rod) and rod["CastOut?"],"Expected a cast rod")
        -- Hold the bobber at a known point so time between samples on the two
        -- games cannot turn ordinary projectile flight into a position mismatch.
        local q=rod:K2_GetActorLocation()
        rod.Bobber:SetSimulatePhysics(false)
        rod.Bobber:K2_SetWorldLocation({X=q.X+475,Y=q.Y+65,Z=q.Z-15},false,{},true)
        rod:StartFishing()
    elseif command=="fishbite" then
        assert(rod and name(held)==name(rod) and rod["CastOut?"],"Expected an active cast")
        rod["Catchable?"]=true
    end
    local fish={}
    local kismet=StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
    local isLive=StaticFindObject("/Script/Engine.KismetSystemLibrary:IsValid")
    each("BP_CaughtFish_C",c,function(a)
        -- FindAllOf walks the UObject array; DestroyActor removes a fish from the
        -- level before GC reclaims the object. Count only usable native actors.
        if isLive(kismet,a) and a.SpawnType==0 and valid(a.RootComponent) then fish[#fish+1]=a end
    end)
    if command=="fishbaseline" then
        s.qaFishBefore={}
        for _,a in ipairs(fish) do s.qaFishBefore[name(a)]=true end
    end
    local catches,details={},{}
    for _,a in ipairs(fish) do
        if s.qaFishBefore and not s.qaFishBefore[name(a)] then
            local entry=ids[name(a)] or {id="0",owner="?"}
            catches[#catches+1]=string.format("%s,%d,%.4f,%s",entry.id,a.Type,a.Weight,entry.owner)
            local q=a:K2_GetActorLocation()
            details[#details+1]=string.format("%s@%.0f,%.0f,%.0f:visible=%s",name(a),q.X,q.Y,q.Z,tostring(not a.bHidden and a.RootComponent:IsVisible()))
            if command=="fishpickcatch" then
                assert(not valid(c.CarryingItem),"Need an empty hand")
                c:PickUpItem(a)
            end
        end
    end
    table.sort(catches)
    local b={rod=rod and (ids[name(rod)] or {}).id or "0",owner=rod and (ids[name(rod)] or {}).owner or "?",
        localRod=rod and name(c.CarryingItem)==name(rod) or false,remoteProp=valid(prop) or false,
        fish=table.concat(catches," "),fishActors=table.concat(details," "),holdingFish=valid(c.CarryingItem) and c.CarryingItem:GetClass():GetFName():ToString()=="BP_CaughtFish_C" or false}
    local shown=b.localRod and rod or prop
    if shown then
        local loc=shown.Bobber:K2_GetComponentLocation()
        b.x,b.y,b.z=loc.X,loc.Y,loc.Z
        b.range=distance(loc,shown:K2_GetActorLocation())
        b.visible=shown.Bobber:IsVisible() and not shown.bHidden
        b.cast=shown["CastOut?"]
        b.line=shown.FishingWire:IsVisible()
        b.ready=shown["CanUse?"]
        b.attached=valid(shown.Bobber:GetAttachParent()) or false
    end
    return b
end
