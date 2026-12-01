-- Disposable two-seat fixture. Click the native Blueprint input on the acting
-- seat and inspect the actual world actors independently of replication reports.
return function(command,c,site,each,spawn)
    local slot=os.getenv("HYDRONEER_NEW_CREATIVE") or os.getenv("HYDRONEER_LOAD_SAVE") or ""
    assert(slot:match("^CastQA[%w_-]+$"),"A disposable CastQA save is required")
    local host=os.getenv("HYDRONEER_PLAY_SEAT")=="A"
    local folder=os.getenv("HYDRONEER_DIAGNOSTICS_DIR")
    local origin=site(c)
    origin.Z=origin.Z-370
    local specs={
        fixed={class="BP_Smelter_C",offset=0},
        mould={class="BP_Mould_C",offset=135},
        pot={class="BP_Crucible_C",offset=210},
        saw={class="BP_Saw_C",offset=280},
        wheel={class="BP_GrindingWheel_C",offset=-225},
        raw={class="BP_UncutEmerald_C",offset=-105},
        emerald={class="BP_GemEmerald_C",offset=-105},
        rawruby={class="BP_UncutRuby_C",offset=-105},
        ruby={class="BP_GemRuby_C",offset=-105},
        rawsapphire={class="BP_UncutSapphire_C",offset=-105},
        sapphire={class="BP_GemSapphire_C",offset=-105}
    }
    local function item(kind)
        local spec=specs[kind]
        local found
        each(spec.class,c,function(a)
            -- The guest temporarily borrows the placed wheel's PaidFor? gate
            -- while a raw gem is held. It remains the same tracked fixture.
            if a.SpawnType~=0 or (kind~="wheel" and not a["PaidFor?"]) then return end
            local p=a:K2_GetActorLocation()
            if (p.X-origin.X)^2+(p.Y-origin.Y)^2 < 650^2 then
                assert(not found,"Multiple "..kind.." fixtures at test site")
                found=a
            end
        end)
        return found
    end
    local function position(kind)
        return {X=origin.X+specs[kind].offset,Y=origin.Y,Z=origin.Z}
    end
    if command=="castsetup" then
        assert(host,"Create casting fixture on host")
        for _,kind in ipairs({"fixed","mould","pot"}) do
            assert(not item(kind),"Test site already contains a "..kind)
            local a=spawn(c,specs[kind].class,position(kind))
            a.RootComponent:SetSimulatePhysics(false)
            if kind=="fixed" then a:ItemIsBuilt(c) end
            a:ToggleSave(false)
        end
    end
    if command=="casttools" then
        assert(host and not item("saw"),"Create the saw once on the host")
        local tool=spawn(c,specs.saw.class,position("saw"))
        tool.RootComponent:SetSimulatePhysics(false)
    elseif command=="castwheelrig" then
        assert(host and not item("wheel") and not item("raw"),"Create the grinding fixture once on the host")
        local wheel=spawn(c,specs.wheel.class,position("wheel"))
        wheel.RootComponent:SetSimulatePhysics(false)
        wheel:ItemIsBuilt(c)
        wheel:ToggleSave(false)
        local raw=spawn(c,specs.raw.class,position("raw"))
        raw.Weight=19.25
        raw:SetResourceSize()
        raw.RootComponent:SetSimulatePhysics(false)
    end
    local fixed,mould,pot,saw=item("fixed"),item("mould"),item("pot"),item("saw")
    local wheel,raw=item("wheel"),item("raw")
    if command=="castnear" then
        local p=(fixed and fixed:K2_GetActorLocation()) or origin
        c["Game Character"]:K2_TeleportTo({X=p.X+72,Y=p.Y-120,Z=p.Z+100},{Pitch=0,Yaw=90,Roll=0})
    elseif command=="castaim" then
        local target=fixed.Pot:K2_GetComponentLocation()
        local eye=c["Game Character"].Camera:K2_GetComponentLocation()
        local x,y,z=target.X-eye.X,target.Y-eye.Y,target.Z+20-eye.Z
        c:SetControlRotation({Pitch=math.deg(math.atan(z,math.sqrt(x*x+y*y))),Yaw=math.deg(math.atan(y,x)),Roll=0})
    elseif command=="castpress" then
        local target=c.CrosshairTraceHit.Actor:Get()
        assert(fixed and target:IsValid() and target:GetAddress()==fixed:GetAddress(),
            "Controller crosshair is not on the fixture smelter")
        local key={KeyName=FName("LeftMouseButton")}
        c:InpActEvt_LMB_K2Node_InputActionEvent_5(key)
        c:InpActEvt_LMB_K2Node_InputActionEvent_6(key)
    elseif command=="castchargefixed" or command=="castrefillfixed" then
        assert(host and fixed,"Expected a host smelter")
        assert(fixed.OreContent==0,"Smelter already contains ore")
        fixed:SetNewLiquidType(1,command=="castchargefixed" and 7.25 or 11.5)
        fixed:SetLiquidHeight()
    elseif command=="castchargepot" or command=="castrefillpot" then
        assert(host and pot,"Expected a host crucible")
        assert(pot.TotalOreContentSize==0,"Crucible already contains ore")
        pot.CurrentLiquidType=1
        pot.TotalOreContentSize=command=="castchargepot" and 13.75 or 3.25
        pot:UpdateVisuals()
    elseif command=="castfaceaway" then
        c:SetControlRotation({Pitch=5,Yaw=-90,Roll=0})
    elseif command=="castmovemould" then
        assert(host and mould,"Move only the test host's mould")
        mould.RootComponent:SetSimulatePhysics(false)
        mould:K2_SetActorLocation({X=origin.X+250,Y=origin.Y-150,Z=origin.Z+75},false,{},true)
    elseif command=="castalign" then
        assert(pot and mould and c.CarryingItem:IsValid() and c.CarryingItem:GetAddress()==pot:GetAddress(),
            "Expected to hold the crucible above the mould")
        local pawn=c["Game Character"]
        local p,q,m=pawn:K2_GetActorLocation(),pot:K2_GetActorLocation(),mould:K2_GetActorLocation()
        pawn:K2_TeleportTo({X=p.X+m.X-q.X,Y=p.Y+m.Y-q.Y,Z=p.Z},pawn:K2_GetActorRotation())
    elseif command=="castfallback" then
        assert(c.CarryingItem:IsValid() and pot and c.CarryingItem:GetAddress()==pot:GetAddress(),"Expected held crucible")
        local hit=c.CrosshairTraceHit.Actor:Get()
        assert(not hit:IsValid() or hit:GetAddress()~=mould:GetAddress(),"Expected crosshair to miss the mould")
        local key={KeyName=FName("LeftMouseButton")}
        c:InpActEvt_LMB_K2Node_InputActionEvent_5(key)
        c:InpActEvt_LMB_K2Node_InputActionEvent_6(key)
    elseif command=="castpickup" then
        assert(pot and not c.CarryingItem:IsValid(),"Expected empty hands and a nearby crucible")
        c:PickUpItem(pot)
    elseif command=="castpicksaw" then
        assert(saw and not c.CarryingItem:IsValid(),"Expected empty hands and the fixture saw")
        c:PickUpItem(saw)
    elseif command=="castpickgem" then
        assert(raw and not c.CarryingItem:IsValid(),"Expected empty hands and the uncut emerald")
        c:PickUpItem(raw)
    elseif command=="castruby" or command=="castsapphire" then
        local cut=command=="castruby" and "ruby" or "sapphire"
        local kind="raw"..cut
        assert(host and not item(kind) and not item(cut),"Create one raw test gem on the host")
        local gem=spawn(c,specs[kind].class,position(kind))
        gem.Weight=cut=="ruby" and 4.25 or 8.5
        gem:SetResourceSize()
        gem.RootComponent:SetSimulatePhysics(false)
    elseif command=="castpickruby" or command=="castpicksapphire" then
        local gem=item(command=="castpickruby" and "rawruby" or "rawsapphire")
        assert(gem and not c.CarryingItem:IsValid(),"Expected empty hands and a raw test gem")
        c:PickUpItem(gem)
    elseif command=="castgrinddrop" then
        local ruby=item("rawruby")
        assert(wheel and ruby and c.CarryingItem:IsValid() and c.CarryingItem:GetAddress()==ruby:GetAddress(),
            "Expected the uncut ruby in the guest's hand")
        wheel:LMBDownIsTarget(wheel.GrindWheel,ruby,c)
        local dropped={}
        c:DropItem(dropped)
        assert(dropped.TrueDrop,"Could not release the raw ruby before host delivery")
    elseif command=="castgrindblocked" then
        local gem=item("rawsapphire")
        assert(gem and c.CarryingItem:IsValid() and c.CarryingItem:GetAddress()==gem:GetAddress(),
            "Expected to hold the raw sapphire")
        -- Recreate a gem overlapping a machine when the player releases it.
        -- Require a real negative native collision check before the click.
        local blocked=false
        local center=fixed.Pot:K2_GetComponentLocation()
        for _,z in ipairs({0,15,-15,30,-30}) do
            for _,x in ipairs({0,25,-25}) do
                gem:K2_SetActorLocation({X=center.X+x,Y=center.Y,Z=center.Z+z},false,{},true)
                local scan={}
                gem:ScanForDropCollision(scan)
                if scan["Can Drop?"]==false then blocked=true; break end
            end
            if blocked then break end
        end
        assert(blocked,"Fixture could not establish a physical drop obstruction")
        wheel:LMBDownIsTarget(wheel.GrindWheel,gem,c)
        local dropped={}
        c:DropItem(dropped)
        assert(not dropped.TrueDrop and c.CarryingItem:IsValid() and c.CarryingItem:GetAddress()==gem:GetAddress(),
            "Expected the native drop to refuse and retain the input")
    elseif command=="castgrind" then
        assert(wheel and raw and c.CarryingItem:IsValid() and c.CarryingItem:GetAddress()==raw:GetAddress(),
            "Expected to hold the uncut emerald at the wheel")
        wheel:LMBDownIsTarget(wheel.GrindWheel,raw,c)
    elseif command=="castempty" then
        assert(c.CarryingItem:IsValid(),"Expected a held fixture tool")
        local dropped={}
        c:DropItem(dropped)
        assert(dropped.TrueDrop,"The native controller could not drop its held tool")
    elseif command=="castsplit" then
        assert(saw and c.CarryingItem:IsValid() and saw:GetAddress()==c.CarryingItem:GetAddress(),"Expected to hold saw")
        local bar
        each("BP_BarGold_C",c,function(a)
            if a.SpawnType==0 and a.Weight==13.75 then
                assert(not bar,"Duplicated unsplit test bar")
                bar=a
            end
        end)
        assert(bar,"Missing 13.75-unit test bar")
        local p=bar:K2_GetActorLocation()
        saw:LMBDownWhileCarrying(c,bar,{X=p.X,Y=p.Y,Z=p.Z},{})
    elseif command=="castpickbar" then
        assert(not c.CarryingItem:IsValid(),"Expected empty hands")
        local bar
        each("BP_BarGold_C",c,function(a)
            if a.SpawnType==0 and a.Weight==7.25 then
                assert(not bar,"Duplicated test ingot")
                bar=a
            end
        end)
        assert(bar,"Missing 7.25-unit test ingot")
        c:PickUpItem(bar)
    elseif command=="castdropbar" then
        local bar=c.CarryingItem
        assert(bar:IsValid() and bar:GetClass():GetFName():ToString()=="BP_BarGold_C" and bar.Weight==7.25,
            "Expected to hold the 7.25-unit test ingot")
        c:DropItem({})
    elseif command=="castfixed" or command=="caststale" then
        assert(fixed and not c.CarryingItem:IsValid(),"Expected empty hands and a nearby smelter")
        if command=="caststale" then
            assert(not host,"Seed stale guest contents only")
            fixed:SetNewLiquidType(1,2.5)
            fixed:SetLiquidHeight()
        end
        fixed:LMBDownIsTarget(fixed.Pot,c.CarryingItem,c)
    elseif command=="castpot" then
        assert(pot and mould and c.CarryingItem:IsValid() and c.CarryingItem:GetAddress()==pot:GetAddress(),
            "Expected to hold the fixture crucible beside the mould")
        local p=mould:K2_GetActorLocation()
        pot:LMBDownWhileCarrying(c,mould,{X=p.X,Y=p.Y,Z=p.Z},{})
    end
    local ids,owners={},{}
    local file=io.open(folder.."/entities.txt","r")
    if file then
        for line in file:lines() do
            local id,label,owner=line:match("^(%d+) (%S+) (%S+)$")
            if id then ids[label],owners[label]=tonumber(id),owner end
        end
        file:close()
    end
    local function netId(a) return a and ids[a:GetFName():ToString()] or 0 end
    local result={fixed=netId(fixed),pot=netId(pot),mould=netId(mould),placed=fixed and fixed["PlacedDown?"] or false,
        fixedWeight=fixed and fixed.OreContent or -1,potWeight=pot and pot.TotalOreContentSize or -1,
        fixedType=fixed and fixed.CurrentLiquidType or -1,potType=pot and pot.CurrentLiquidType or -1,
        holding=pot and c.CarryingItem:IsValid() and pot:GetAddress()==c.CarryingItem:GetAddress() or false,
        bars=0,firstBarOwner="",holdingBar=false,potOwner=pot and owners[pot:GetFName():ToString()] or "",
        saw=netId(saw),sawOwner=saw and owners[saw:GetFName():ToString()] or ""}
    local target=c.CrosshairTraceHit.Actor:Get()
    result.crosshair=target:IsValid() and target:GetFName():ToString() or ""
    result.aimAtSmelter=fixed and target:IsValid() and target:GetAddress()==fixed:GetAddress() or false
    result.aimAtMould=mould and target:IsValid() and target:GetAddress()==mould:GetAddress() or false
    if command=="casttrace" then
        local q=pot:K2_GetActorLocation()
        local a,b={X=q.X,Y=q.Y,Z=q.Z},{X=q.X,Y=q.Y,Z=q.Z-200}
        local color={R=0,G=0,B=0,A=1}
        local sys=StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
        local out={}
        result.traceHit=sys:LineTraceSingle(pot,a,b,0,false,{},0,out,true,color,color,0)
        local hit=out.Actor and out.Actor:Get()
        result.traceActor=hit and hit:IsValid() and hit:GetFName():ToString() or ""
    end
    if pot and mould then
        local p,m=pot:K2_GetActorLocation(),mould:K2_GetActorLocation()
        result.potOffset=math.sqrt((p.X-m.X)^2+(p.Y-m.Y)^2)
        result.potAbove=p.Z-m.Z
    end
    result.wheel=netId(wheel)
    local uncut=item("raw")
    result.raw=netId(uncut)
    result.rawWeight=uncut and uncut.Weight or -1
    result.rawOwner=uncut and owners[uncut:GetFName():ToString()] or ""
    local polished=item("emerald")
    result.emerald=netId(polished)
    result.emeraldWeight=polished and polished.Weight or -1
    result.holdingEmerald=polished and c.CarryingItem:IsValid() and polished:GetAddress()==c.CarryingItem:GetAddress() or false
    result.emeraldOwner=polished and owners[polished:GetFName():ToString()] or ""
    for _,kind in ipairs({"rawruby","ruby","rawsapphire","sapphire"}) do
        local a=item(kind)
        result[kind]=netId(a)
        result[kind.."Weight"]=a and a.Weight or -1
        result[kind.."Owner"]=a and owners[a:GetFName():ToString()] or ""
        result[kind.."InHand"]=a and c.CarryingItem:IsValid() and c.CarryingItem:GetAddress()==a:GetAddress() or false
    end
    result.emptyHand=not c.CarryingItem:IsValid()
    local found={}
    each("BP_ParentBar_C",c,function(a)
        if a.SpawnType~=0 then return end
        local p=a:K2_GetActorLocation()
        if (p.X-origin.X)^2+(p.Y-origin.Y)^2>1200^2 then return end
        result.bars=result.bars+1
        if a.Weight==7.25 then
            result.firstBarOwner=owners[a:GetFName():ToString()] or ""
            result.holdingBar=c.CarryingItem:IsValid() and c.CarryingItem:GetAddress()==a:GetAddress()
        end
        found[#found+1]=string.format("%d/%s/%.3f",netId(a),a:GetClass():GetFName():ToString(),a.Weight)
    end)
    table.sort(found)
    result.outputs=table.concat(found," ")
    return result
end
