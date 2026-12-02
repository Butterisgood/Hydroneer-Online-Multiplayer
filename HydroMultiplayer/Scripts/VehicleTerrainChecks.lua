-- Disposable world fixture for exercising the native vehicle terrain actions.
return function(op,c,pawn,tag)
    local p=pawn:K2_GetActorLocation()
    local plot,best
    for _,w in ipairs(FindAllOf("BP_HydroVoxelWorld_C") or {}) do
        if w:IsValid() and w:IsCreated() then
            local o=w:K2_GetActorLocation()
            local d=(o.X-p.X)^2+(o.Y-p.Y)^2
            if not best or d<best then plot,best=w,d end
        end
    end
    assert(plot,"No loaded dig plot")
    local center=plot:K2_LocalToGlobal({X=0,Y=0,Z=0})
    local point={X=center.X,Y=center.Y,Z=plot.TOPSOIL:K2_GetComponentLocation().Z}
    local folder=os.getenv("HYDRONEER_DIAGNOSTICS_DIR")
    if op=="sample" then
        local at=plot:K2_GlobalToLocal(point,0)
        local query=assert(io.open(folder.."/voxel.query","w"))
        query:write(plot:GetFName():ToString()," ",at.X," ",at.Y," ",at.Z," 9")
        query:close()
        os.remove(folder.."/voxel.values")
        assert(package.loadlib(os.getenv("HYDRONEER_MOD_SCRIPTS").."/VoxelPatchBatch.dll","sample_plot"))()
        local samples=assert(io.open(folder.."/voxel.values","rb"))
        local bytes=samples:read("*a")
        samples:close()
        assert(#bytes==19^3*4,"Incomplete fixture sample")
        local out=assert(io.open(folder.."/vehicleterrain-"..tag..".bin","wb"))
        out:write(bytes)
        out:close()
        return plot:GetFName():ToString()
    elseif op=="prepare" then
        local at=plot:K2_GlobalToLocal(point,0)
        local data=StaticFindObject("/Script/Voxel.Default__VoxelDataTools")
        for z=0,3 do
            for y=-2,2 do
                for x=-2,2 do
                    if x*x+y*y+z*z<=10 then
                        data:SetValue(plot,{X=at.X+x,Y=at.Y+y,Z=at.Z+z},-1)
                    end
                end
            end
        end
        return plot:GetFName():ToString()
    end
    local specimen=_G.HydroTerrainVehicleFixture
    if op=="dismount" then
        if specimen and specimen.actor:IsValid() then
            c:Possess(pawn)
            specimen.actor:K2_DestroyActor()
        end
        _G.HydroTerrainVehicleFixture=nil
        return "dismounted"
    elseif op=="cut" then
        assert(specimen and specimen.actor:IsValid(),"Mount a test vehicle first")
        local actor,kind=specimen.actor,specimen.kind
        assert(c.Pawn:GetAddress()==actor:GetAddress(),"Test driver is no longer in the seat")
        if kind=="roller" then
            actor["Voxel World"]=plot
            actor:TryVoxelDig(actor.RollerDigRef2)
        else
            local result={}
            actor:Dig(result)
        end
        local part=kind=="roller" and actor.RollerDigRef2 or kind=="mole" and actor.DrillDigPivot or actor.DigLocation
        local p=part:K2_GetComponentLocation()
        local a=actor:K2_GetActorLocation()
        local rr=part.RelativeLocation
        return string.format("%s edited=%s head=%.0f,%.0f,%.0f point=%.0f,%.0f,%.0f actor=%.0f,%.0f,%.0f relative=%.0f,%.0f,%.0f %s",
            actor:GetClass():GetFName():ToString(),tostring(plot["BeenEdited?"]),p.X,p.Y,p.Z,point.X,point.Y,point.Z,
            a.X,a.Y,a.Z,rr.X,rr.Y,rr.Z,part:GetFullName())
    end

    local species={roller="BP_HydroRoller", mole="BP_HydroMole", thaw="BP_HydroThaw"}
    local name=assert(species[op],"Unknown vehicle")
    assert(not specimen or not specimen.actor:IsValid(),"Dismount the previous test vehicle first")
    local types={roller=5,mole=7,thaw=13}
    local class=name.."_C"
    local existing={}
    for _,actor in ipairs(FindAllOf(class) or {}) do existing[actor:GetAddress()]=true end
    local shop=FindFirstOf("BP_VehicleStore_C")
    assert(shop and shop:IsValid(),"No loaded vehicle seller")
    local old=shop.Vehicle
    shop.Vehicle=types[op]
    local ok,err=pcall(function() shop:SpawnVehicle() end)
    shop.Vehicle=old
    assert(ok,tostring(err))
    local actor
    for _,candidate in ipairs(FindAllOf(class) or {}) do
        if candidate:IsValid() and not existing[candidate:GetAddress()] then actor=candidate; break end
    end
    assert(actor and actor.RootComponent:IsValid(),"The vehicle seller did not spawn "..name)
    _G.HydroTerrainVehicleFixture={kind=op,actor=actor}
    actor:SetActorTickEnabled(false)
    actor.MovementComponent:Deactivate()
    actor.Body:SetSimulatePhysics(false)
    local spawn={X=point.X-160,Y=point.Y,Z=point.Z+100}
    actor:K2_SetActorLocationAndRotation(spawn,{Pitch=0,Yaw=0,Roll=0},false,{},true)
    local actual=actor:K2_GetActorLocation()
    assert((actual.X-spawn.X)^2+(actual.Y-spawn.Y)^2<40^2,"Could not move the test vehicle to the plot")
    c:Possess(actor)
    assert(c.Pawn:GetAddress()==actor:GetAddress(),"Test vehicle was not possessed")
    if op=="roller" then
        actor.RollerState=1
        actor.RollerDigRef2:SetMobility(2)
        actor.RollerDigRef2:K2_SetWorldLocation({X=point.X,Y=point.Y,Z=point.Z-80},false,{},true)
    else
        local location={X=point.X-100,Y=point.Y,Z=point.Z+15}
        local pivot=op=="mole" and actor.DrillDigPivot or actor.DigLocation
        pivot:SetMobility(2)
        pivot:K2_SetWorldLocation(location,false,{},true)
        pivot:K2_SetWorldRotation({Pitch=-8,Yaw=0,Roll=0},false,{},true)
        if op=="mole" then
            actor.DrillHead:SetMobility(2)
            actor.DrillHead:K2_SetWorldLocation(location,false,{},true)
            actor.DrillSpeed=50
            actor.UsingDrill=true
        else
            actor.DigSpeed=0.75
            actor.IsDigging=true
        end
    end
    return name
end
