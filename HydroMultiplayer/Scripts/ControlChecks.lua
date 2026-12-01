-- Exercise the normal widget and placed-control input paths on a disposable copy.
return function(op,c,pawn)
    assert((os.getenv("HYDRONEER_LOAD_SAVE") or ""):match("^ControlQA[%w_-]*$"),"Requires a ControlQA save")
    local holder=op:match("^holder%-(%w+)$")
    if holder then return dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/HolderChecks.lua")(holder,c,pawn) end
    local world=c:GetWorld()
    local function each(class,visit)
        for _,a in ipairs(FindAllOf(class) or {}) do
            if a:IsValid() and not a:IsActorBeingDestroyed() and a.SpawnType==0 and
                a:GetWorld():IsValid() and a:GetWorld():GetAddress()==world:GetAddress() then visit(a) end
        end
    end
    if op=="seed" then
        assert(os.getenv("HYDRONEER_PLAY_SEAT")=="A")
        local p=pawn:K2_GetActorLocation()
        for i,cls in ipairs({"BP_DirtResource_C","BP_OreIron_C","BP_OreGold_C"}) do
            local a=world:SpawnActor(FindObject("BlueprintGeneratedClass",cls),{X=p.X+i*50,Y=p.Y+200,Z=p.Z+100},{})
            a:PaidForItem()
            a.Weight=i+0.625
            a:SetResourceSize()
            a:SetDoNotClear(i==3)
            a:ToggleSave(false)
        end
        return "seeded"
    end
    if op=="counts" then
        local n={}
        for _,cls in ipairs({"BP_DirtResource_C","BP_OreIron_C","BP_OreGold_C"}) do
            local count=0
            each(cls,function(a) if a.Weight==#n+1.625 and a.RootComponent:IsValid() then count=count+1 end end)
            n[#n+1]=count
        end
        return table.concat(n," ")
    end
    if op=="dirt" or op=="raw" or op=="confirm" or op=="cancel" then
        local ui=c.OpenUI
        assert(ui:IsValid() and ui:GetClass():GetFName():ToString()=="UI_EscMenu_C","Open the escape menu first")
        local events={dirt="BndEvt__ClearDirtChunks_K2Node_ComponentBoundEvent_17_OnButtonClickedEvent__DelegateSignature",
            raw="BndEvt__ClearRawResources_K2Node_ComponentBoundEvent_16_OnButtonClickedEvent__DelegateSignature",
            confirm="BndEvt__ClearConfirmButton_K2Node_ComponentBoundEvent_2_OnButtonClickedEvent__DelegateSignature",
            cancel="BndEvt__CancelClearButton_K2Node_ComponentBoundEvent_15_OnButtonClickedEvent__DelegateSignature"}
        ui[events[op]](ui)
        return op
    end
    local kind,action=op:match("^(%a+)%-(%w+)$")
    assert(kind=="lever" or kind=="keypad")
    local cls=kind=="lever" and "BP_LogicLever_C" or "BP_LogicKeypad_C"
    local found
    each(cls,function(a)
        local p=a:K2_GetActorLocation()
        local x,y=kind=="lever" and 22900 or 23100,kind=="lever" and 6700 or 5300
        if a["PlacedDown?"] and math.abs(p.X-x)<20 and math.abs(p.Y-y)<20 and math.abs(p.Z-300)<20 then found=a end
    end)
    assert(found,"Fixture missing from copied farm")
    if kind=="keypad" and action=="watch" then
        if not _G.HydroControlSignal then
            local cls=found:GetClass()
            while cls:IsValid() and cls:GetFName():ToString()~="BP_ParentLogic_C" do cls=cls:GetSuperStruct() end
            local state={name=found:GetFName():ToString(),count=0,value=""}
            local path=assert(cls:GetFullName():match(" (.+)$"))..":CastLogicOut"
            RegisterHook(path,function(ctx,component,signal)
                local actor=ctx:get()
                if actor:GetFName():ToString()==state.name then
                    local v=signal:get()
                    state.value=type(v)=="string" and v or v:ToString()
                    state.count=state.count+1
                end
            end)
            _G.HydroControlSignal=state
        end
        return "watching"
    elseif kind=="keypad" and action=="signal" then
        local state=assert(_G.HydroControlSignal,"Start observation first")
        return tostring(state.count).." | "..state.value
    elseif action=="near" then
        local p=found:K2_GetActorLocation()
        pawn:K2_TeleportTo({X=p.X-110,Y=p.Y,Z=p.Z+95},{Pitch=0,Yaw=0,Roll=0})
    elseif action~="state" then
        assert(action=="flip" or action=="Enter" or action=="Clear" or action:match("^%d$"))
        local component=kind=="lever" and found.Lever or found[action]
        assert(component:IsValid(),"Missing control component")
        found:LMBDownIsTarget(component,c.CarryingItem,c)
    end
    if kind=="keypad" then return found.Logic:ToString().." | "..found.TextRender.Text:ToString() end
    local r=found.Lever.RelativeRotation
    return string.format("%s | %.2f %.2f %.2f",found.Logic:ToString(),r.Pitch,r.Yaw,r.Roll)
end
