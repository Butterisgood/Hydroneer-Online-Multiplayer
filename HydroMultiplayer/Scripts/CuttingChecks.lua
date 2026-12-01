-- Independent native actor counts for a disposable knife and gem-chisel test.
return function(command,c,site,each,spawn)
    local slot=os.getenv("HYDRONEER_NEW_CREATIVE") or os.getenv("HYDRONEER_LOAD_SAVE") or ""
    assert(slot:match("^CastQA[%w_-]+$"),"A disposable CastQA save is required")
    local origin=site(c)
    origin.Y,origin.Z=origin.Y+100,origin.Z-370
    local classes={knife="BP_CookingKnife_C",tool="BP_ChiselGem_C",corn="BP_VegCorn_C",
        cut="BP_CutCorn_C",gem="BP_GemSapphire_C",seed="BP_SeedCarrot_C"}
    local function collect(class)
        local items={}
        each(class,c,function(a)
            local p=a:K2_GetActorLocation()
            if a.SpawnType==0 and (p.X-origin.X)^2+(p.Y-origin.Y)^2<590^2 then items[#items+1]=a end
        end)
        return items
    end
    local function single(kind)
        local actors=collect(classes[kind])
        assert(#actors==1,"Expected one "..kind.." at the test site")
        return actors[1]
    end
    if command=="cutqasetup" then
        assert(os.getenv("HYDRONEER_PLAY_SEAT")=="A","Setup requires the test host")
        for _,class in pairs(classes) do assert(#collect(class)==0,"Test site occupied by "..class) end
        for i,kind in ipairs({"knife","tool","corn","gem"}) do
            local a=spawn(c,classes[kind],{X=origin.X+45*i,Y=origin.Y,Z=origin.Z})
            if kind=="corn" or kind=="gem" then
                a.Weight=kind=="corn" and 8.5 or 12.75
                a:SetResourceSize()
            end
            a.RootComponent:SetSimulatePhysics(false)
        end
    elseif command=="cutqaseedsetup" then
        assert(os.getenv("HYDRONEER_PLAY_SEAT")=="A" and #collect(classes.seed)==0,"Expected an empty seed test cell")
        local bag=spawn(c,classes.seed,{X=origin.X+130,Y=origin.Y+30,Z=origin.Z})
        bag.Stacks=9
        bag:SetStackMaterial()
        bag.RootComponent:SetSimulatePhysics(false)
    elseif command=="cutqanear" then
        local pawn=c["Game Character"]
        local location={X=origin.X+80,Y=origin.Y-190,Z=origin.Z+135}
        pawn:K2_SetActorLocation(location,false,{},true)
        local p=pawn:K2_GetActorLocation()
        assert((p.X-location.X)^2+(p.Y-location.Y)^2<20^2,"Test player did not reach cutting site")
    elseif command=="cutqaknife" or command=="cutqachisel" then
        assert(not c.CarryingItem:IsValid(),"Expected an empty hand")
        c:PickUpItem(single(command=="cutqaknife" and "knife" or "tool"))
    elseif command=="cutqacorn" or command=="cutqaveg" or command=="cutqagem" or command=="cutqaseed" then
        local targets={cutqacorn="corn",cutqaveg="cut",cutqagem="gem",cutqaseed="seed"}
        local kind=targets[command]
        local tool,target=single(kind=="gem" and "tool" or "knife"),single(kind)
        assert(c.CarryingItem:IsValid() and c.CarryingItem:GetAddress()==tool:GetAddress(),"Expected fixture tool in hand")
        local p=target:K2_GetActorLocation()
        tool:LMBDownWhileCarrying(c,target,{X=p.X,Y=p.Y,Z=p.Z},{})
    elseif command=="cutqadrop" then
        c:DropItem({})
    end
    local ids={}
    local file=io.open(os.getenv("HYDRONEER_DIAGNOSTICS_DIR").."/entities.txt","r")
    if file then
        for line in file:lines() do
            local id,name,owner=line:match("^(%d+) (%S+) (%S+)$")
            if id then ids[name]={id,owner} end
        end
        file:close()
    end
    local result={hand=c.CarryingItem:IsValid() and c.CarryingItem:GetClass():GetFName():ToString() or "-"}
    for kind,class in pairs(classes) do
        local rows={}
        for _,a in ipairs(collect(class)) do
            local state=ids[a:GetFName():ToString()] or {"0","?"}
            local weight=(kind=="knife" or kind=="tool") and 0 or kind=="seed" and a.Stacks or a.Weight
            rows[#rows+1]=string.format("%s/%s/%.3f",state[1],state[2],weight)
        end
        table.sort(rows)
        result[kind]=table.concat(rows," ")
    end
    return result
end
