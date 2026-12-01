-- Called only for guest-side world items. Keep the visible machine and its
-- mesh collision while removing the native inputs that would create loot.
return function()
    local categories={}
    local system=StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
    local roots={
        BP_ParentHarvester_C="harvester",
        BP_LogicCompressor_C="compressor",
        BP_HookLogicSaw_C="saw",
        BP_Mill_C="mill",
        BP_ParentDrill_C="drill",
    }
    local function category(actor)
        local cls=actor:GetClass()
        local name=cls:GetFName():ToString()
        if categories[name]~=nil then return categories[name] end
        local kind
        while cls:IsValid() do
            kind=roots[cls:GetFName():ToString()]
            if kind then break end
            cls=cls:GetSuperStruct()
        end
        categories[name]=kind or false
        return kind
    end
    local function block(actor,state,field,collision)
        local component=actor[field]
        if not component or not component:IsValid() then return end
        -- Harvester and compressor toggle collision when powered, whereas
        -- the saw toggles GenerateOverlapEvents. Gate the independent switch.
        local value
        if collision then value=component:GetCollisionEnabled()
        else value=component:GetGenerateOverlapEvents() end
        if state[field]==nil then state[field]={original=value,collision=collision} end
        if collision then
            if value~=0 then component:SetCollisionEnabled(0) end
        elseif value then component:SetGenerateOverlapEvents(false) end
    end
    local function guard(actor,rec)
        if rec.machineState==false then return end
        local state=rec.machineState
        if not state then
            local kind=category(actor)
            if not kind then rec.machineState=false; return end
            state={kind=kind}
            rec.machineState=state
        end
        if state.kind=="harvester" then
            block(actor,state,"Harvesting",false)
        elseif state.kind=="compressor" then
            block(actor,state,"EntryBox",false)
            block(actor,state,"LowerBox",false)
        elseif state.kind=="mill" then
            block(actor,state,"Box",false)
        elseif state.kind=="saw" then
            block(actor,state,"SawBox",true)
        elseif state.kind=="drill" then
            -- Both the water-input path and the local lever read On?. Pausing
            -- actor tick alone leaves DrillCooldown running on the timer manager.
            if state.switch==nil then
                state.switch=actor["On?"]
                system:K2_ClearTimer(actor,"DrillCooldown")
            end
            block(actor,state,"Lever",true)
            if actor["On?"] then actor["On?"]=false end
            if actor["Drilling?"] then actor:StopDrill() end
        end
    end
    local function restore(actor,rec)
        local state=rec.machineState
        if not state then return end
        if state.kind=="drill" then actor["On?"]=state.switch end
        for field,setting in pairs(state) do
            if type(setting)=="table" then
                local component=actor[field]
                if component and component:IsValid() then
                    if setting.collision then component:SetCollisionEnabled(setting.original)
                    else component:SetGenerateOverlapEvents(setting.original) end
                end
            end
        end
        rec.machineState=nil
    end
    return {guard=guard,restore=restore}
end
