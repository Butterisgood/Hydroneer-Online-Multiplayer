return function(command,c,site,each,spawn)
    local slot=os.getenv("HYDRONEER_NEW_CREATIVE") or os.getenv("HYDRONEER_LOAD_SAVE") or ""
    assert(slot:match("^CastQASoup[%w_-]+$"),"Expected a disposable CastQASoup save")
    local host=os.getenv("HYDRONEER_PLAY_SEAT")=="A"
    local o=site(c)
    o.Z=o.Z-370
    local function find(cls)
        local actor,count=nil,0
        each(cls,c,function(a)
            local p=a:K2_GetActorLocation()
            if a.SpawnType==0 and (p.X-o.X)^2+(p.Y-o.Y)^2<700^2 then actor,count=a,count+1 end
        end)
        return actor,count
    end
    local pot=find("BP_CookingPot_C")
    local bowl=find("BP_EmptySoupBowl_C")
    if command=="soupsetup" then
        assert(host and not pot and not bowl)
        pot=spawn(c,"BP_CookingPot_C",o)
        pot.RootComponent:SetSimulatePhysics(false)
        bowl=spawn(c,"BP_EmptySoupBowl_C",{X=o.X+110,Y=o.Y,Z=o.Z})
        bowl.RootComponent:SetSimulatePhysics(false)
        pot["HasWater?"]=true
        pot:SetBroth()
        for i,cls in ipairs({"BP_CutCarrot_C","BP_CutCorn_C"}) do
            local a=spawn(c,cls,{X=o.X+260,Y=o.Y,Z=o.Z})
            a.Weight=i==1 and 4.5 or 2.25
            pot.AC_Storage:AddItemToStorage(a)
        end
        pot:FullHeat()
    elseif command=="soupnear" then
        c["Game Character"]:K2_TeleportTo({X=o.X-90,Y=o.Y-125,Z=o.Z+100},{Pitch=0,Yaw=45,Roll=0})
    elseif command=="souppick" then
        assert(pot and not c.CarryingItem:IsValid())
        c:PickUpItem(pot)
    elseif command=="soupdrop" then
        assert(pot and c.CarryingItem:IsValid() and c.CarryingItem:GetAddress()==pot:GetAddress())
        c:DropItem({})
    elseif command=="soupserve" or command=="souprepeat" then
        assert(pot and c.CarryingItem:IsValid() and c.CarryingItem:GetAddress()==pot:GetAddress())
        local target=command=="soupserve" and assert(bowl,"Missing empty bowl") or find("BP_SoupBowl_C")
        local p=target:K2_GetActorLocation()
        pot:LMBDownWhileCarrying(c,target,{X=p.X,Y=p.Y,Z=p.Z},{})
    end
    local full,count=find("BP_SoupBowl_C")
    local _,emptyCount=find("BP_EmptySoupBowl_C")
    local result={pot=pot~=nil,water=pot and pot["HasWater?"] or false,held=false,qty=-1,potRecipe="",bowls=count,
        empties=emptyCount,serving="",decor="",broth=false,weight=-1,id=0,owner=""}
    local function ingredients(rows,veg,amount)
        local result={}
        for i=1,#rows do
            local cls=rows[i][veg]
            result[i]=(cls and cls:IsValid() and cls:GetFName():ToString() or "-")..":"..rows[i][amount]
        end
        return table.concat(result,",")
    end
    if pot then
        result.qty=#pot.SoupContents
        result.potRecipe=ingredients(pot.SoupContents,"Veg_4_FEE0C3484EF3760F489FB9B72073DCDE","TotalWeight_7_BD04969D4DADD5606A6A90A5027AF7BF")
        result.held=c.CarryingItem:IsValid() and c.CarryingItem:GetAddress()==pot:GetAddress()
    end
    if full then
        result.weight=full.Weight
        result.broth=full.LiquidMesh:IsVisible()
        result.serving=ingredients(full.CraftedMaterials,"Resource_3_CDB91F804F0CE0577D10B3BF85DC6D96","Weight_9_E0392D0F418E30BE21013C98B25D0507")
        local meshes={}
        for i=0,2 do
            local comp=full["VegMesh"..i]
            local mesh=comp.StaticMesh
            if mesh:IsValid() then meshes[#meshes+1]=mesh:GetFName():ToString()..string.format(":%.6g",comp.RelativeScale3D.X) end
        end
        result.decor=table.concat(meshes,",")
    end
    local f=io.open(os.getenv("HYDRONEER_DIAGNOSTICS_DIR").."/entities.txt","r")
    if f then
        for line in f:lines() do
            local id,name,owner=line:match("^(%d+) (%S+) (%S+)")
            if full and name==full:GetFName():ToString() then result.id=tonumber(id) end
            if pot and name==pot:GetFName():ToString() then result.owner=owner end
        end
        f:close()
    end
    return result
end
