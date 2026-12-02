-- Guest carry messages can update the native bucket, pan and shovel inputs.
-- Metal and crafted resource state is authored by the host, even while carried.
local bars={
    BP_BarIron_C=true, BP_BarGold_C=true, BP_BarCloutium_C=true,
    BP_BarCorestone_C=true, BP_BarShard_C=true, BP_BarScrap_C=true,
}
local currency={
    BP_Coin_C=true, BP_FarmGuildToken_C=true, BP_ProspectGuildToken_C=true, BP_ScoutGuildToken_C=true,
}
local seeds={
    BP_SeedBeetroot_C=true, BP_SeedBroccoli_C=true, BP_SeedCarrot_C=true, BP_SeedCorn_C=true,
    BP_SeedOnion_C=true, BP_SeedTomato_C=true, BP_DecSeedBells_C=true, BP_DecSeedBirch_C=true,
    BP_DecSeedBush_C=true, BP_DecSeedCactus_C=true, BP_DecSeedDaisy_C=true, BP_DecSeedFlower_C=true,
    BP_DecSeedMaple_C=true, BP_DecSeedPine_C=true,
}
local crafted={
    BP_CraftedAxe_C="Axe", BP_CraftedDagger_C="Dagger", BP_CraftedSword_C="Sword",
    BP_CraftedRing_C="Ring", BP_CraftedNecklace_C="Necklace",
}
local gems={BP_GemEmerald_C=true,BP_GemOnyx_C=true,BP_GemRuby_C=true,BP_GemSapphire_C=true,BP_GemDiamond_C=true}
local resourceField="Resource_3_CDB91F804F0CE0577D10B3BF85DC6D96"
local weightField="Weight_9_E0392D0F418E30BE21013C98B25D0507"
local function isSoup(class) return class=="BP_CookingPot_C" or class=="BP_SoupBowl_C" end
local function hostOnly(class)
    return class=="BP_Crucible_C" or class=="BP_Smelter_C" or class=="BP_Anvil_C" or class=="BP_MasterworkDesign_C"
        or class=="BP_CaughtFish_C" or bars[class] or currency[class] or seeds[class] or crafted[class]~=nil or isSoup(class)
end
local function finiteFloat(value)
    local n=tonumber(value)
    if n and n>=0 and n<=3.40282347e38 then return n end
end
local function importIngredients(item,baseClass,arrayField,classField,amountField,rows,names,weights)
    local base=FindObject("BlueprintGeneratedClass",baseClass)
    if not base or not base:IsValid() or not item:IsA(base) then return false end
    if #rows==0 then
        -- UE4 imports "()" into a struct array as one default-valued entry.
        -- Both ingredient schemas contain only a class reference and a float.
        item[arrayField]:Empty()
        return #item[arrayField]==0
    end
    local prop
    base:ForEachProperty(function(p) if p:GetFName():ToString()==arrayField then prop=p end end)
    if not prop then return false end
    -- FArrayProperty allocates and imports the structs. UE4SS 3.0.1 cannot
    -- assign these dynamic arrays using a Lua table.
    prop:ImportText("("..table.concat(rows,",")..")",prop:ContainerPtrToValuePtr(item,0),0,item)
    local imported=item[arrayField]
    if #imported~=#rows then return false end
    for i,name in ipairs(names) do
        local cls=imported[i][classField]
        if not cls or not cls:IsValid() or cls:GetFName():ToString()~=name
            or string.format("%.9g",imported[i][amountField])~=weights[i] then return false end
    end
    return true
end
local soup
local function soupState()
    if not soup then
        soup=dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/SoupContents.lua")(importIngredients,finiteFloat,resourceField,weightField)
    end
    return soup
end
local function craftToken(item)
    local rows=item.CraftedMaterials
    if #rows>3 then return "-" end -- Native anvil has three ingredient slots.
    local slots={}
    for i=1,#rows do
        local row=rows[i]
        local cls=row[resourceField]
        local name=cls and cls:IsValid() and cls:GetFName():ToString()
        local weight=finiteFloat(row[weightField])
        if not (bars[name] or gems[name]) or not weight then return "-" end
        -- The parent recipe assigns material slots starting at mesh element 1.
        local mat=item.StaticMesh:GetMaterial(i)
        local matName=mat and mat:IsValid() and mat:GetFName():ToString() or "-"
        slots[i]=string.format("%s:%.9g:%s",name,weight,matName)
    end
    return "R"..table.concat(slots,",")
end
local function applyRecipe(item,class,token)
    if token:sub(1,1)~="R" or token:find(",,",1,true) or token:match("^R,") or token:sub(-1)=="," then return false end
    local rows,names,weights,materials={},{},{},{}
    local product=crafted[class]
    for slot in token:sub(2):gmatch("[^,]+") do
        local name,number,mat=slot:match("^(BP_%w+_C):([^:]+):([%w_%-]+)$")
        local weight=finiteFloat(number)
        if #rows>=3 or not (bars[name] or gems[name]) or not weight then return false end
        local package=name:sub(1,-3)
        local path="/Game/WorldObj/Items/Resources/"..package.."."..name
        rows[#rows+1]=string.format("(%s=BlueprintGeneratedClass'%s',%s=%.9g)",resourceField,path,weightField,weight)
        names[#rows]=name
        weights[#rows]=string.format("%.9g",weight)
        if mat:match("^M_[%w_]+$") then
            materials[#rows]="/Game/Meshes/UsedItems/Resources/CraftedResources/"..product.."/"..mat.."."..mat
        elseif mat=="MI_Corestone_Crafted_"..product then
            materials[#rows]="/Game/Materials/Corestone/"..mat.."."..mat
        end
    end
    if not importIngredients(item,"BP_ParentCraftedResource_C","CraftedMaterials",resourceField,weightField,rows,names,weights) then return false end
    if class=="BP_CraftedRing_C" then item:SetRingMesh()
    elseif class=="BP_CraftedNecklace_C" then item:SetNecklaceMesh() end
    for i,path in pairs(materials) do
        local mat=StaticFindObject(path) -- Hard references on the crafted item's class.
        if mat and mat:IsValid() then item.StaticMesh:SetMaterial(i,mat) end
    end
    item:UpdateDescription()
    return true
end
local function contents(item, class)
    if class=="BP_MasterworkDesign_C" then
        return "D"..item.DesignName:ToString()
    elseif class=="BP_Lantern_C" then
        return item["On?"] and "L1" or "L0"
    elseif isSoup(class) then
        return soupState().read(item,class)
    elseif class=="BP_Crucible_C" then
        return string.format("M%d,%.9g,%d,%.9g",item.CurrentLiquidType,item.TotalOreContentSize,
            item.WorkingOnType,item.AC_Heat.Heat)
    elseif class=="BP_Smelter_C" then
        return string.format("M%d,%.9g",item.CurrentLiquidType,item.OreContent)
    elseif class=="BP_CaughtFish_C" then
        return string.format("F%d,%.9g",item.Type,item.AC_Heat.Heat)
    elseif bars[class] then
        return string.format("H%.9g",item.AC_Heat.Heat)
    elseif class=="BP_Anvil_C" then
        return "A"..item.AnvilType
    elseif currency[class] then
        return "N"..item.Amount
    elseif seeds[class] then
        return "N"..item.Stacks
    elseif crafted[class] then
        return craftToken(item)
    end
    if class == "BP_Bucket_C" or class == "BP_Pan_C" then
        return string.format("C%d,%d,%d,%d,%d,%d,%d", item["HasLiquidType?"], item.DirtLoads,
            item.IceLoads, item.DirtQualityAverage, item.Vein,
            item.WaterMesh:IsVisible() and 1 or 0, item.DirtMesh:IsVisible() and 1 or 0)
    end
    if class:match("Shovel") and item.Dirt and item.Dirt:IsValid() then
        return string.format("S%d,%d,%d",item.DirtQuality,item.Vein,item.Dirt:IsVisible() and 1 or 0)
    end
    return "-"
end

local function apply(item, class, token)
    if type(token) ~= "string" or token=="-" or #token>320 then return end
    if isSoup(class) then return soupState().apply(item,class,token) end
    if crafted[class] then
        return craftToken(item)==token or applyRecipe(item,class,token)
    end
    if #token>80 or contents(item,class)==token then return end
    if class=="BP_MasterworkDesign_C" then
        local name=token:match("^D([%w_]+)$")
        if name and name~="None" then
            item.DesignName=FName(name)
            item:InitDesign()
        end
        return
    elseif class=="BP_Lantern_C" then
        if token=="L1" or token=="L0" then item:ToggleLight(token=="L1") end
        return
    elseif class=="BP_Smelter_C" then
        local metal,amount=token:match("^M([0-6]),([^,]+)$")
        amount=finiteFloat(amount)
        if metal and amount then
            item:SetNewLiquidType(tonumber(metal),amount)
            item:SetLiquidHeight()
        end
        return
    elseif class=="BP_Crucible_C" then
        local metal,amount,working,heat=token:match("^M([0-6]),([^,]+),([0-6]),([^,]+)$")
        amount,heat=finiteFloat(amount),finiteFloat(heat)
        if metal and amount and heat then
            item.CurrentLiquidType,item.TotalOreContentSize=tonumber(metal),amount
            item.WorkingOnType,item.AC_Heat.Heat=tonumber(working),heat
            item:UpdateVisuals()
        end
        return
    elseif class=="BP_CaughtFish_C" then
        local species,heat=token:match("^F(%d+),([^,]+)$")
        species,heat=tonumber(species),finiteFloat(heat)
        if not species or species>13 or not heat then return end
        local changed=item.Type~=species
        if changed then
            item.Type=species
            item:LoadFishType()
        end
        if changed or item.AC_Heat.Heat~=heat then
            item.AC_Heat.Heat=heat
            item:HeatUpdated(heat)
        end
        return
    elseif bars[class] then
        local heat=finiteFloat(token:match("^H(.+)$"))
        if heat then
            item.AC_Heat.Heat=heat
            item:HeatUpdated(heat)
        end
        return
    elseif class=="BP_Anvil_C" then
        local recipe=token:match("^A([0-5])$")
        if recipe then item.AnvilType=tonumber(recipe) end
        return
    elseif currency[class] or seeds[class] then
        local count=tonumber(token:match("^N(%d+)$"))
        if count and count<=2147483647 then
            if currency[class] then
                item.Amount=count
                item:CheckForCostumeChange()
            else
                item.Stacks=count
                item:SetStackMaterial()
            end
        end
        return
    end
    if class == "BP_Bucket_C" or class == "BP_Pan_C" then
        local liquid,dirt,ice,quality,vein,wet,soil=token:match("^C([012]),(%d+),(%d+),(%-?%d+),(%d+),([01]),([01])$")
        if not liquid then return end
        dirt,ice,quality,vein=tonumber(dirt),tonumber(ice),tonumber(quality),tonumber(vein)
        if dirt>10000 or ice>10000 or math.abs(quality)>100000 or vein>255 then return end
        item["HasLiquidType?"],item.DirtLoads,item.IceLoads=tonumber(liquid),dirt,ice
        item.DirtQualityAverage,item.Vein=quality,vein
        item.WaterMesh:SetVisibility(wet=="1",true)
        item.DirtMesh:SetVisibility(soil=="1",true)
    elseif class:match("Shovel") then
        local quality,vein,show=token:match("^S(%-?%d+),(%d+),([01])$")
        if not quality or math.abs(tonumber(quality))>100000 or tonumber(vein)>255 then return end
        item.DirtQuality,item.Vein=tonumber(quality),tonumber(vein)
        item.Dirt:SetVisibility(show=="1",true)
    end
end
local function applyCarry(item,class,token)
    if not hostOnly(class) then apply(item,class,token) end
end
local function readCarry(item,class)
    if hostOnly(class) then return "-" end
    return contents(item,class)
end
return {read=contents,apply=apply,hostOnly=hostOnly,applyCarry=applyCarry,readCarry=readCarry,crafted=crafted}
