-- Real ore crosses the paid smelter's native intake volume on a disposable save.
return function(op,c,site,each,spawn)
    local slot=os.getenv("HYDRONEER_NEW_CREATIVE") or os.getenv("HYDRONEER_LOAD_SAVE") or ""
    assert(slot:match("^CastQA[%w_-]+$"),"Requires an isolated casting fixture")
    local host=os.getenv("HYDRONEER_PLAY_SEAT")=="A"
    local origin=site(c)
    local function nearby(class,match)
        local found
        each(class,c,function(a)
            if a.SpawnType~=0 or not a["PaidFor?"] or (match and a.Weight~=4.625) then return end
            local p=a:K2_GetActorLocation()
            if (p.X-origin.X)^2+(p.Y-origin.Y)^2<700^2 then
                assert(not found,"Ambiguous test item")
                found=a
            end
        end)
        return found
    end
    local station=assert(nearby("BP_Smelter_C"),"Missing casting fixture")
    local center=station.Cylinder:K2_GetComponentLocation()
    local ore=nearby("BP_OreGold_C",true)
    if op=="feedsetup" then
        assert(host and not ore and station.OreContent==0,"Expected an empty host fixture")
        ore=spawn(c,"BP_OreGold_C",{X=center.X+220,Y=center.Y,Z=center.Z+30})
        ore.Weight=4.625
        ore:SetResourceSize()
    elseif op=="feedpickup" then
        assert(not host and ore and not c.CarryingItem:IsValid(),"Expected a free guest hand and ore")
        c:PickUpItem(ore)
    elseif op=="feedrelease" then
        assert(not host and ore and c.CarryingItem:IsValid() and ore:GetAddress()==c.CarryingItem:GetAddress())
        -- Release above the intake. The guest and the host receive the usual
        -- drop velocity, then native gravity takes the ore through the volume.
        local result={}
        c:DropItem(result)
        assert(result.TrueDrop,"Native drop was obstructed")
        ore:K2_SetActorLocation({X=center.X,Y=center.Y,Z=center.Z+85},false,{},true)
        ore.RootComponent:SetPhysicsLinearVelocity({X=0,Y=0,Z=-30},false,FName("None"))
    end
    return {ore=ore~=nil,held=ore and c.CarryingItem:IsValid() and c.CarryingItem:GetAddress()==ore:GetAddress() or false,
        weight=station.OreContent,metal=station.CurrentLiquidType,overlap=station.Cylinder:GetGenerateOverlapEvents()}
end
