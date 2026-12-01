-- Exercise the rod rack in the imported ControlQA farm. Keep only names and
-- network IDs between commands; rack pickups can replace a native actor.
return function(op,c,pawn)
    assert((os.getenv("HYDRONEER_LOAD_SAVE") or ""):match("^ControlQA[%w_-]*$"),"Requires a copied ControlQA farm")
    local world=c:GetWorld()
    local function valid(a) return a and a:IsValid() and not a:IsActorBeingDestroyed() end
    local function same(a,b) return valid(a) and valid(b) and a:GetAddress()==b:GetAddress() end
    local function name(a) return a and a:IsValid() and a:GetFName():ToString() or "-" end
    local function live(cls)
        local found={}
        for _,a in ipairs(FindAllOf(cls) or {}) do
            if valid(a) and a.SpawnType==0 and a:GetWorld():IsValid() and a:GetWorld():GetAddress()==world:GetAddress() then
                found[#found+1]=a
            end
        end
        return found
    end
    local rack
    for _,a in ipairs(live("BP_ShelfRodStorage_C")) do
        local p=a:K2_GetActorLocation()
        if math.abs(p.X-23100)<20 and math.abs(p.Y-7200)<20 and math.abs(p.Z-700)<20 and a["PlacedDown?"] then rack=a end
    end
    assert(rack,"Imported fixture rack missing at 23100,7200,700")
    local entities={}
    local f=io.open(os.getenv("HYDRONEER_DIAGNOSTICS_DIR").."/entities.txt","r")
    if f then
        for line in f:lines() do
            local id,label,owner=line:match("^(%d+) (%S+) (%S+)")
            if id then entities[label]={id,owner} end
        end
        f:close()
    end
    local state=_G.HydroRodRackFixture or {}
    _G.HydroRodRackFixture=state
    local rod,storedCount,firstSlot= nil,0,nil
    for _,a in ipairs(live("BP_Rod_C")) do
        local label=name(a)
        local entry=entities[label]
        if label==state.rod or (state.id and entry and entry[1]==state.id) then rod=a end
        if same(a.BeingStoredBy,rack) or same(a:GetAttachParentActor(),rack) then
            storedCount=storedCount+1
            local slot=name(a.RootComponent:GetAttachParent())
            if not state.rod and (not firstSlot or slot<firstSlot) then rod,firstSlot=a,slot end
        end
    end
    if op=="seed" and not rod then
        assert(os.getenv("HYDRONEER_PLAY_SEAT")=="A","Seeding requires the test host")
        local cls=FindObject("BlueprintGeneratedClass","BP_Rod_C")
        if not cls:IsValid() then cls=LoadAsset("/Game/WorldObj/Items/Tools/BP_Rod.BP_Rod_C") end
        local p=rack:K2_GetActorLocation()
        rod=world:SpawnActor(cls,{X=p.X-90,Y=p.Y,Z=p.Z+120},{Pitch=0,Yaw=0,Roll=0})
        rod:PaidForItem()
        rod:ToggleSave(false)
        rod:ShelfItem(rack)
        rack:NewItemToShelf(rod)
        assert(same(rod.BeingStoredBy,rack) and same(rod:GetAttachParentActor(),rack),"Native shelf rejected seed rod")
        storedCount=storedCount+1
    end
    if rod then
        state.rod=name(rod)
        local entry=entities[state.rod]
        if entry then state.id=entry[1] end
    end
    local function aimAt(p)
        local eye=pawn.Camera:K2_GetComponentLocation()
        local x,y,z=p.X-eye.X,p.Y-eye.Y,p.Z-eye.Z
        c:SetControlRotation({Pitch=math.deg(math.atan(z,math.sqrt(x*x+y*y))),Yaw=math.deg(math.atan(y,x)),Roll=0})
    end
    if op=="near" then
        local p=rack:K2_GetActorLocation()
        pawn:K2_TeleportTo({X=p.X-120,Y=p.Y,Z=p.Z+90},{Pitch=0,Yaw=0,Roll=0})
        aimAt(p)
    elseif op=="pickup" then
        assert(rod and (same(rod.BeingStoredBy,rack) or same(rod:GetAttachParentActor(),rack)) and not valid(c.CarryingItem),
            "Expected a shelved rod and a free hand")
        c:PickUpItem(rod)
    elseif op=="away" then
        local p=rack:K2_GetActorLocation()
        pawn:K2_TeleportTo({X=p.X-170,Y=p.Y,Z=p.Z+120},{Pitch=0,Yaw=180,Roll=0})
        c:SetControlRotation({Pitch=0,Yaw=180,Roll=0})
    elseif op=="lift" then
        assert(rod and not valid(rod.BeingStoredBy) and not valid(c.CarryingItem),"Expected loose fixture rod and a free hand")
        c:PickUpItem(rod)
    elseif op=="aim" then
        local center,extent={},{}
        rack:GetActorBounds(true,center,extent,false)
        local eye=pawn.Camera:K2_GetComponentLocation()
        local start={X=eye.X,Y=eye.Y,Z=eye.Z}
        local system=StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
        local ignore={pawn}
        if valid(c.CarryingItem) then ignore[#ignore+1]=c.CarryingItem end
        local black={R=0,G=0,B=0,A=1}
        local offsets={0,-0.8,0.8,-0.45,0.45,-0.95,0.95,-0.25,0.25,-0.6,0.6}
        local function findShelf()
            for _,z in ipairs(offsets) do
                for _,y in ipairs(offsets) do
                    for _,x in ipairs({0,-0.8,0.8}) do
                        local p={X=center.X+x*extent.X,Y=center.Y+y*extent.Y,Z=center.Z+z*extent.Z}
                        local hit={}
                        if system:LineTraceSingle(c,start,p,0,true,ignore,0,hit,true,black,black,0)
                            and hit.Actor and same(hit.Actor:Get(),rack) then return p end
                    end
                end
            end
        end
        local p=assert(findShelf(),"No exposed part of the fixture rack visible from the camera")
        aimAt(p)
    elseif op=="drop" or op=="store" then
        assert(rod and same(c.CarryingItem,rod),"Expected fixture rod in this hand")
        local hit=c.CrosshairTraceHit.Actor:Get()
        assert(same(hit,rack)==(op=="store"),"Crosshair hit "..name(hit)..", rack="..name(rack))
        local out={}
        c:DropItem(out)
        assert(out.TrueDrop or not valid(c.CarryingItem),"Native drop was obstructed")
    else assert(op=="state" or op=="seed","Unknown holder check") end
    local entry=rod and entities[name(rod)]
    return string.format("rack=%s rod=%s id=%s owner=%s stored=%s slot=%s hand=%s countBefore=%d hit=%s",
        name(rack),name(rod),entry and entry[1] or "-",entry and entry[2] or "-",
        tostring(rod and same(rod.BeingStoredBy,rack) or false),rod and name(rod.RootComponent:GetAttachParent()) or "-",
        name(c.CarryingItem),storedCount,name(c.CrosshairTraceHit.Actor:Get()))
end
