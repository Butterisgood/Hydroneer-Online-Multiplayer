-- The native Blueprint click functions run after the controller has resolved
-- the hit component and held tool. Their guest copies keep their normal aim
-- and input bindings, but the native tool-use gate prevents local production.
return function(seat,actions,tracked,byAddress,publish,playing)
    local recipes=dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/CraftRecipes.lua")
    local guarded,hooks,wheels={},{},{}
    local controller
    local function valid(actor) return actor and actor:IsValid() end
    local function same(a,b) return valid(a) and valid(b) and a:GetAddress()==b:GetAddress() end
    local function record(actor)
        if valid(actor) then return tracked[byAddress[actor:GetAddress()]] end
    end
    local function queue(verb,target,tool)
        local dst,src=record(target),record(tool)
        if dst and (not valid(tool) or src) then actions.craft(byAddress[dst.address],src and byAddress[src.address] or 0,verb) end
    end
    local function active(actor)
        return playing() and valid(controller) and valid(actor) and guarded[actor:GetAddress()]
    end
    local function heldClick(ctx,instigator,hit)
        local tool=ctx:get()
        if not active(tool) or not same(instigator:get(),controller) or not same(controller.CarryingItem,tool) then return end
        local target=hit:get()
        local class=tool:GetClass():GetFName():ToString()
        local targetClass=valid(target) and target:GetClass():GetFName():ToString()
        local receiver=recipes.pourTargets[class]
        if receiver and targetClass~=receiver then
            target=recipes.receiverBelow(tool)
            targetClass=valid(target) and target:GetClass():GetFName():ToString()
        end
        local verb=recipes.match(class,targetClass)
        if verb and verb~="cast_smelter" then queue(verb,target,tool) end
    end
    local function stationClick(ctx,component,held,instigator)
        local target=ctx:get()
        local guard=active(target)
        if not guard or not same(instigator:get(),controller) then return end
        if guard.wheel then
            local tool=held:get()
            if guard.blocked and same(tool,controller.CarryingItem) then
                local source=record(tool)
                if source and recipes.uncut[source.class] then queue("grind_gem",target,tool) end
            end
        else
            queue("cast_smelter",target,nil)
        end
    end
    local function recipeClick(ctx,left)
        local target=ctx:get()
        if active(target) then queue(left:get() and "recipe_left" or "recipe_right",target,nil) end
    end
    local function hook(rec,event,fn)
        local path=rec.asset..":"..event
        local ok,err=pcall(RegisterHook,path,fn)
        if not ok then publish("craft-error.txt",path.." "..tostring(err)) end
        return ok
    end
    local function holdingRawGem()
        if not playing() or not valid(controller) then return false end
        local held=record(controller.CarryingItem)
        return held and recipes.uncut[held.class] or false
    end
    -- The wheel checks PaidFor? at the start of its native click and has no
    -- CanUse? flag. Only borrow that gate on a purchased, installed wheel
    -- while this guest actually has a networked raw gem in hand.
    local function updateWheel(g,rawHeld)
        local a=g.actor
        local shouldBlock=rawHeld and record(a) and a.SpawnType==0 and a["PlacedDown?"]
        if shouldBlock and a["PaidFor?"] then
            a["PaidFor?"]=false
            g.blocked=true
        elseif g.blocked and not shouldBlock then
            a["PaidFor?"]=true
            g.blocked=false
        end
    end
    local function handChanged(ctx)
        if not same(ctx:get(),controller) then return end
        local raw=holdingRawGem()
        for _,g in pairs(wheels) do
            if valid(g.actor) and not g.actor:IsActorBeingDestroyed() then updateWheel(g,raw) end
        end
    end
    local retryingDrop=false
    local function dropped(ctx,result)
        if retryingDrop or not playing() or not same(ctx:get(),controller) then return end
        local item=controller.CarryingItem
        local guard=valid(item) and guarded[item:GetAddress()]
        -- DropItem uses the same cooldown as LMB. Restore the actual gate
        -- just for its native collision, shelving and hand-release checks.
        if guard and guard.gated and guard.restore and not item["CanUse?"] and not result:get() then
            retryingDrop=true
            item["CanUse?"]=true
            local out={}
            local ok,err=pcall(function() controller:DropItem(out) end)
            if valid(item) and not item:IsActorBeingDestroyed() then item["CanUse?"]=false end
            retryingDrop=false
            if ok then result:set(out.TrueDrop==true) else publish("craft-error.txt",tostring(err)) end
        end
        handChanged(ctx)
    end
    local api={}
    function api.forget(addr) guarded[addr],wheels[addr]=nil,nil end
    function api.guard(rec)
        if seat~="B" then return end
        local cls=rec.class
        if not (recipes.held[cls] or recipes.stations[cls] or cls=="BP_Anvil_C") then return end
        if hooks[cls]==nil then
            if cls=="BP_Anvil_C" then hooks[cls]=hook(rec,"SetAnvilType",recipeClick)
            elseif recipes.held[cls] then hooks[cls]=hook(rec,"LMBDownWhileCarrying",heldClick)
            else hooks[cls]=hook(rec,"LMBDownIsTarget",stationClick) end
        end
        if not hooks[cls] then return end
        local a=rec.actor
        local addr=a:GetAddress()
        if hooks.hand==nil and (recipes.held[cls] or cls=="BP_GrindingWheel_C") then
            local pc={asset="/Game/BP_GameController.BP_GameController_C"}
            local pickup=hook(pc,"PickUpItem",handChanged)
            local drop=hook(pc,"DropItem",dropped)
            hooks.hand=pickup and drop
        end
        if recipes.held[cls] and not hooks.hand then return end
        if cls=="BP_GrindingWheel_C" then
            if hooks.hand then
                local g=wheels[addr] or setmetatable({wheel=true},{__index=rec})
                guarded[addr],wheels[addr]=g,g
                updateWheel(g,holdingRawGem())
            end
            return
        end
        if not guarded[addr] then
            guarded[addr]=setmetatable({gated=cls~="BP_Anvil_C",restore=cls~="BP_Anvil_C" and a["CanUse?"]},{__index=rec})
        end
        if cls~="BP_Anvil_C" and a["CanUse?"] then a["CanUse?"]=false end
    end
    function api.tick(c)
        controller=c
        local raw=next(wheels) and holdingRawGem()
        for addr,g in pairs(guarded) do
            if not valid(g.actor) or g.actor:IsActorBeingDestroyed() then guarded[addr],wheels[addr]=nil,nil
            elseif g.wheel then updateWheel(g,raw)
            elseif g.gated and g.actor["CanUse?"] then
                g.restore=true
                g.actor["CanUse?"]=false
            end
        end
    end
    function api.release()
        for _,g in pairs(guarded) do
            if valid(g.actor) and not g.actor:IsActorBeingDestroyed() then
                if g.wheel and g.blocked then g.actor["PaidFor?"]=true end
                if g.gated then g.actor["CanUse?"]=g.restore end
            end
        end
        controller=nil
        guarded,wheels={},{}
    end
    local function within(a,b,limit)
        local p,q=a:K2_GetActorLocation(),b:K2_GetActorLocation()
        return (p.X-q.X)^2+(p.Y-q.Y)^2+(p.Z-q.Z)^2<=limit^2
    end
    function api.perform(verb,id,toolId,c,peer,held,tick,owner)
        owner=owner or "B"
        local dst,tool=tracked[id],tracked[toolId]
        if not dst or not valid(dst.actor) or dst.actor:IsActorBeingDestroyed() or dst.owner~="-" or held==id
            or not dst.actor["PaidFor?"] or valid(dst.actor.BeingStoredBy) then return "unavailable" end
        if not valid(peer) then return "wait" end
        if not within(peer,dst.actor,650) then return "out_of_reach" end
        local cycle=verb=="recipe_left" or verb=="recipe_right"
        if toolId~=0 then
            if not tool or not valid(tool.actor) or tool.actor:IsActorBeingDestroyed() or held==toolId
                or not tool.actor["PaidFor?"] or toolId==id then return "unavailable" end
            local recentGrindDrop=verb=="grind_gem" and tool.owner=="-" and (tool.lastGuestOwner or "B")==owner and tick and tool.lastGuestTick
                and tick>=tool.lastGuestTick and tick-tool.lastGuestTick<=20
            if tool.owner~=owner and not recentGrindDrop then return tool.owner=="-" and "wait" or "unavailable" end
            if not within(tool.actor,dst.actor,650) then return "out_of_reach" end
        end
        local product
        if cycle then
            if toolId~=0 or dst.class~="BP_Anvil_C" then return "invalid_recipe" end
            dst.actor:SetAnvilType(verb=="recipe_left")
        else
            if (verb=="cast_smelter" and toolId~=0) or recipes.match(tool and tool.class,dst.class)~=verb then return "invalid_recipe" end
            local done,why,result=recipes.perform(verb,tool and tool.actor,dst.actor,c,peer)
            if not done then return why or "rejected" end
            product=result
        end
        dst.staticPose,dst.restingPose=nil,nil
        if tool then tool.staticPose,tool.restingPose=nil,nil end
        return "applied",product
    end
    return api
end
