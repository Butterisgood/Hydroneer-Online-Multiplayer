-- The pot stores cooked vegetable classes and total weights. A serving keeps
-- the same recipe in BP_ParentCraftedResource.CraftedMaterials. Its Blueprint
-- gives each topping a random scale once, when the host serves the bowl.
return function(importIngredients,finiteFloat,resourceField,weightField)
    local vegetables={BP_CutBeetroot_C=true,BP_CutBroccoli_C=true,BP_CutCarrot_C=true,
        BP_CutCorn_C=true,BP_CutOnion_C=true,BP_CutTomato_C=true}
    local vegField="Veg_4_FEE0C3484EF3760F489FB9B72073DCDE"
    local totalField="TotalWeight_7_BD04969D4DADD5606A6A90A5027AF7BF"
    local function schema(pot)
        if pot then return "SoupContents",vegField,totalField,"BP_CookingPot_C" end
        return "CraftedMaterials",resourceField,weightField,"BP_ParentCraftedResource_C"
    end
    local function ingredients(item,pot)
        local field,veg,amount=schema(pot)
        local entries=item[field]
        if #entries>3 then return end
        local slots={}
        for i=1,#entries do
            local row=entries[i]
            local cls=row[veg]
            local name=cls and cls:IsValid() and cls:GetFName():ToString()
            local weight=finiteFloat(row[amount])
            if not vegetables[name] or not weight then return end
            slots[i]=string.format("%s:%.9g",name,weight)
            if not pot then
                local scale=item["VegMesh"..(i-1)].RelativeScale3D
                slots[i]=slots[i]..string.format(":%.9g",scale.X)
            end
        end
        return table.concat(slots,",")
    end
    local function read(item,class)
        local pot=class=="BP_CookingPot_C"
        local slots=ingredients(item,pot)
        if not slots then return "-" end
        if pot then return string.format("P%d,%.9g/%s",item["HasWater?"] and 1 or 0,item.AC_Heat.Heat,slots) end
        return "B/"..slots
    end
    local function apply(item,class,token)
        local pot=class=="BP_CookingPot_C"
        local header,slots=token:match("^([^/]+)/([^/]*)$")
        if not header or slots:sub(1,1)=="," or slots:sub(-1)=="," or slots:find(",,",1,true) then return false end
        local wet,heat
        if pot then
            wet,heat=header:match("^P([01]),(.+)$")
            heat=finiteFloat(heat)
            if not wet or not heat then return false end
        elseif header~="B" then return false end
        local field,veg,amount,base=schema(pot)
        local changed=ingredients(item,pot)~=slots
        if changed then
            local rows,names,weights,scales={}, {}, {}, {}
            for slot in slots:gmatch("[^,]+") do
                local name,number,scale
                if pot then name,number=slot:match("^(BP_%w+_C):([^:]+)$")
                else
                    name,number,scale=slot:match("^(BP_%w+_C):([^:]+):([^:]+)$")
                    scale=finiteFloat(scale)
                    if not scale or scale>1000 then return false end
                end
                local weight=finiteFloat(number)
                if #rows>=3 or not vegetables[name] or not weight then return false end
                local path="/Game/WorldObj/Items/Resources/Veg/"..name:sub(1,-3).."."..name
                rows[#rows+1]=string.format("(%s=BlueprintGeneratedClass'%s',%s=%.9g)",veg,path,amount,weight)
                names[#rows],weights[#rows],scales[#rows]=name,string.format("%.9g",weight),scale
            end
            if not importIngredients(item,base,field,veg,amount,rows,names,weights) then return false end
            if pot then
                item:SetVegMesh()
            else
                local null=StaticFindObject("/Script/Engine.Default__Actor").Owner
                for i=1,3 do
                    local component=item["VegMesh"..(i-1)]
                    local name=names[i]
                    if name then
                        local path="/Game/WorldObj/Items/Resources/Veg/"..name:sub(1,-3)..".Default__"..name
                        local defaults=StaticFindObject(path)
                        if not defaults or not defaults:IsValid() then return false end
                        component:SetStaticMesh(defaults.SoupTopperMesh)
                        local s=scales[i]
                        component:SetRelativeScale3D({X=s,Y=s,Z=s})
                    else component:SetStaticMesh(null) end
                end
                item.LiquidMesh:SetVisibility(#names>0,false)
                item:UpdateDescription()
            end
        end
        if pot then
            local water=wet=="1"
            if changed or item["HasWater?"]~=water then item["HasWater?"]=water; item:SetBroth() end
            if string.format("%.9g",item.AC_Heat.Heat)~=string.format("%.9g",heat) then
                item.AC_Heat.Heat=heat
                item:HeatUpdated(heat)
            end
        end
        return true
    end
    return {read=read,apply=apply}
end
