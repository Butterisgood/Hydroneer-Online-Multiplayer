-- Exercise the shipped hammer and the actual two ingredient slots in a disposable pair.
return function(command,c,site,each,spawn)
    local slot=os.getenv("HYDRONEER_NEW_CREATIVE") or os.getenv("HYDRONEER_LOAD_SAVE") or ""
    assert(slot:match("^CastQA[%w_-]+$"),"Expected a disposable CastQA save")
    local host=os.getenv("HYDRONEER_PLAY_SEAT")=="A"
    local o=site(c)
    o.X,o.Z=o.X-1800,o.Z-370
    local function find(cls)
        local found,count=nil,0
        each(cls,c,function(a)
            local p=a:K2_GetActorLocation()
            if a.SpawnType==0 and (p.X-o.X)^2+(p.Y-o.Y)^2<575^2 then found,count=a,count+1 end
        end)
        return found,count
    end
    local anvil=find("BP_Anvil_C")
    if command=="anvilsetup" then
        assert(host and not anvil,"Create this fixture once on host")
        anvil=spawn(c,"BP_Anvil_C",o)
        anvil.RootComponent:SetSimulatePhysics(false)
        anvil:ItemIsBuilt(c)
        anvil:ToggleSave(false)
        anvil.AnvilType=3 -- Cycle to 4 using the guest input before smithing.
        local hammer=spawn(c,"BP_BlacksmithHammer_C",{X=o.X+130,Y=o.Y-50,Z=o.Z})
        hammer.RootComponent:SetSimulatePhysics(false)
    end
    local hammer=find("BP_BlacksmithHammer_C")
    if command=="anvilnear" then
        if c.CarryingItem:IsValid() then c:DropItem({}) end
        c["Game Character"]:K2_TeleportTo({X=o.X+100,Y=o.Y-165,Z=o.Z+110},{Pitch=0,Yaw=90,Roll=0})
    elseif command=="anvilnext" then
        assert(anvil)
        anvil:SetAnvilType(true)
    elseif command=="anvilprior" then
        assert(anvil)
        anvil:SetAnvilType(false)
    elseif command=="anvilsupply" then
        assert(host and anvil and not find("BP_GemRuby_C") and not find("BP_BarIron_C"))
        for i,cls in ipairs({"BP_BarIron_C","BP_GemRuby_C"}) do
            local p=anvil["Placement"..i]:K2_GetComponentLocation()
            local a=spawn(c,cls,{X=p.X,Y=p.Y,Z=p.Z})
            a.Weight=i==1 and 8.5 or 2.25
            a:SetResourceSize()
            a.RootComponent:SetSimulatePhysics(false)
            if i==1 then a.AC_Heat.Heat=95; a:HeatUpdated(95) end
        end
    elseif command=="anvilpick" then
        assert(hammer and not c.CarryingItem:IsValid())
        c:PickUpItem(hammer)
    elseif command=="anvilhammer" then
        assert(anvil and hammer and c.CarryingItem:IsValid() and c.CarryingItem:GetAddress()==hammer:GetAddress())
        local p=anvil:K2_GetActorLocation()
        hammer:LMBDownWhileCarrying(c,anvil,{X=p.X,Y=p.Y,Z=p.Z},{})
    end
    local ring,count=find("BP_CraftedRing_C")
    local bar=find("BP_BarIron_C")
    local ruby=find("BP_GemRuby_C")
    local result={rings=count,recipe=anvil and anvil.AnvilType or -1,placed=anvil and anvil["PlacedDown?"] or false,
        iron=bar and bar.Weight or -1,ruby=ruby and ruby.Weight or -1,heat=bar and bar.AC_Heat.Heat or -1,
        held=hammer and c.CarryingItem:IsValid() and c.CarryingItem:GetAddress()==hammer:GetAddress() or false,
        slots="",composition="",materials="",mesh="",id=0}
    if anvil then
        for i=1,#anvil.Resources do
            local a=anvil.Resources[i]
            result.slots=result.slots..(a and a:IsValid() and a:GetClass():GetFName():ToString() or "-").." "
        end
    end
    if ring then
        local ingredients={}
        local materials={}
        for i=1,#ring.CraftedMaterials do
            local row=ring.CraftedMaterials[i]
            local cls=row.Resource_3_CDB91F804F0CE0577D10B3BF85DC6D96
            ingredients[i]=(cls and cls:IsValid() and cls:GetFName():ToString() or "-")..":"..row.Weight_9_E0392D0F418E30BE21013C98B25D0507
            local mat=ring.StaticMesh:GetMaterial(i)
            materials[i]=mat and mat:IsValid() and mat:GetFName():ToString() or "-"
        end
        result.composition=table.concat(ingredients,",")
        result.materials=table.concat(materials,",")
        local mesh=ring.StaticMesh.StaticMesh
        result.mesh=mesh:IsValid() and mesh:GetFName():ToString() or ""
        local f=io.open(os.getenv("HYDRONEER_DIAGNOSTICS_DIR").."/entities.txt","r")
        if f then
            for line in f:lines() do
                local id,name=line:match("^(%d+) (%S+)")
                if name==ring:GetFName():ToString() then result.id=tonumber(id); break end
            end
            f:close()
        end
    end
    return result
end
