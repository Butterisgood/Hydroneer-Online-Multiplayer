-- One isolated host-produced dirt chunk. The guest releases it through
-- the real item network at a powered T1 intake and observes the host result.
return function(command,c,pos,host,s,each,spawn,_,nearbyOutputs)
    pos={X=pos.X,Y=pos.Y,Z=pos.Z+1800}
    local function name(a) return a:GetFName():ToString() end
    local function resolve(ref)
        if ref and not ref.dead then
            local a=ref.weak:Get()
            if a:IsValid() and not a:IsActorBeingDestroyed() and a.RootComponent:IsValid() then return a end
        end
    end
    if command=="ironclear" then
        if host then
            local dirt,rig=resolve(s.ironDirtRef),resolve(s.ironRigRef)
            if dirt and not dirt.BeingCarriedBy:IsValid() and not dirt.BeingStoredBy:IsValid() then dirt:K2_DestroyActor() end
            if rig and name(rig)==s.ironRig then rig:K2_DestroyActor() end
        end
        -- Product ownership cannot be inferred from proximity; leave any
        -- harvested ore in this disposable world as an ordinary test output.
        s.ironRig,s.ironDirt,s.ironDirtRef,s.ironRigRef=nil,nil,nil,nil
        s.ironBefore,s.ironProducts=nil,nil
        return {cleared=true}
    end
    local rig=resolve(s.ironRigRef)
    if not rig and not s.ironRigRef then
        each("BP_HarvesterT1_C",c,function(a)
            local p=a:K2_GetActorLocation()
            if a["PlacedDown?"] and (p.X-pos.X)^2+(p.Y-pos.Y)^2+(p.Z-pos.Z)^2<20^2 then
                local ref=_G.HydroActorReference(a)
                if resolve(ref) then
                    assert(not rig,"Multiple harvesters occupy the test cell")
                    rig,s.ironRigRef=a,ref
                end
            end
        end)
    end
    if command=="ironsetup" then
        assert(host and not rig,"Expected an empty host fixture")
        rig=spawn(c,"BP_HarvesterT1_C",pos)
        rig.RootComponent:SetSimulatePhysics(false)
        rig:ItemIsBuilt(StaticFindObject("/Script/Engine.Default__Actor").Owner)
        rig:ToggleSave(false)
        s.ironRig,s.ironRigRef=name(rig),_G.HydroActorReference(rig)
        rig.AC_Durability.Durability=100
        rig["Water?"]=true
        rig:ToggleHarvester(true)
        rig.Harvesting:SetCollisionEnabled(1)
        local p=rig.Harvesting:K2_GetComponentLocation()
        local dirt=spawn(c,"BP_DirtResource_C",{X=p.X+200,Y=p.Y,Z=p.Z})
        dirt.Weight,dirt.DirtQuality=2.375,1
        dirt:SetResourceSize()
        dirt.RootComponent:SetSimulatePhysics(false)
        s.ironDirt,s.ironDirtRef=name(dirt),_G.HydroActorReference(dirt)
    end
    if not rig then return {found=false} end
    local dirt=resolve(s.ironDirtRef)
    if not host and not s.ironDirtRef then
        each("BP_DirtResource_C",c,function(a)
            if a.SpawnType~=0 or a.Weight~=2.375 then return end
            local p=a:K2_GetActorLocation()
            if (p.X-pos.X)^2+(p.Y-pos.Y)^2+(p.Z-pos.Z)^2<600^2 then
                local ref=_G.HydroActorReference(a)
                if resolve(ref) then
                    assert(not dirt,"Ambiguous replicated test dirt")
                    dirt,s.ironDirt,s.ironDirtRef=a,name(a),ref
                end
            end
        end)
    end
    local out=rig.SpawnLocation:K2_GetComponentLocation()
    s.ironBefore=s.ironBefore or nearbyOutputs(c,out)
    if command=="ironpickup" then
        assert(not host and dirt and not c.CarryingItem:IsValid(),"Expected the replicated dirt and a free guest hand")
        c:PickUpItem(dirt)
    elseif command=="ironrelease" then
        assert(not host and dirt and c.CarryingItem:IsValid() and name(c.CarryingItem)==s.ironDirt)
        local q=rig.Harvesting:K2_GetComponentLocation()
        local result={}
        c:DropItem(result)
        assert(result.TrueDrop,"Local release was obstructed")
        dirt.RootComponent:SetSimulatePhysics(false)
        dirt:K2_SetActorLocation({X=q.X,Y=q.Y,Z=q.Z},false,{},true)
    end
    s.ironProducts=s.ironProducts or {}
    for label in pairs(nearbyOutputs(c,out)) do
        if not s.ironBefore[label] then s.ironProducts[label]=true end
    end
    local products={}
    for label in pairs(s.ironProducts) do products[#products+1]=label end
    table.sort(products)
    if command=="ironstop" then
        assert(host and name(rig)==s.ironRig,"Only stop the host's test harvester")
        rig["Water?"]=false
        rig:ToggleHarvester(false)
    end
    local timer=StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
    local result={found=true,dirt=dirt~=nil,chunk=s.ironDirt or "",products=table.concat(products,","),count=#products,
        holding=dirt and c.CarryingItem:IsValid() and name(c.CarryingItem)==s.ironDirt or false,
        overlap=rig.Harvesting:GetGenerateOverlapEvents(),spinning=timer:K2_IsTimerActive(rig,"Spinner"),
        drumRoll=rig.Drum3.RelativeRotation.Roll}
    return result
end
