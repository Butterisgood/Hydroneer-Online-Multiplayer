-- These are the manual production clicks in the shipped Blueprints. Only the
-- host runs their gameplay effects; class names received over the wire never
-- select a Lua method or determine the class, weight or amount of a product.
local recipes = {
    held = {
        BP_Crucible_C = true, BP_BlacksmithHammer_C = true, BP_Saw_C = true,
        BP_ChiselGem_C = true, BP_CookingKnife_C = true, BP_CookingPot_C = true,
    },
    stations = {BP_Smelter_C = true, BP_GrindingWheel_C = true},
}

local function classSet(prefix, names)
    local classes = {}
    for _, name in ipairs(names) do classes["BP_" .. prefix .. name .. "_C"] = true end
    return classes
end

local vegetables = {"Beetroot", "Broccoli", "Carrot", "Corn", "Onion", "Tomato"}
local wholeVeg = classSet("Veg", vegetables)
local cutVeg = classSet("Cut", vegetables)
local seedBags = classSet("Seed", vegetables)
local decorativeSeeds = classSet("DecSeed", {"Bells", "Birch", "Bush", "Cactus", "Daisy", "Flower", "Maple", "Pine"})
local bars = classSet("Bar", {"Iron", "Gold", "Cloutium", "Corestone", "Shard", "Scrap"})
local minerals = {"Diamond", "Emerald", "Onyx", "Ruby", "Sapphire"}
local gems = classSet("Gem", minerals)
recipes.uncut = classSet("Uncut", minerals)
local currencies = classSet("", {"Coin", "FarmGuildToken", "ProspectGuildToken", "ScoutGuildToken"})

function recipes.match(tool, target)
    if target == "BP_Smelter_C" then return "cast_smelter" end
    if target == "BP_GrindingWheel_C" and recipes.uncut[tool] then return "grind_gem" end
    if tool == "BP_Crucible_C" and target == "BP_Mould_C" then return "cast_crucible" end
    if tool == "BP_CookingPot_C" and target == "BP_EmptySoupBowl_C" then return "pour_soup" end
    if tool == "BP_BlacksmithHammer_C" and target == "BP_Anvil_C" then return "hammer_anvil" end
    if tool == "BP_ChiselGem_C" and gems[target] then return "split_item" end
    if tool == "BP_Saw_C" and bars[target] then return "split_item" end
    if tool == "BP_CookingKnife_C" then
        if wholeVeg[target] then return "cut_veg" end
        if cutVeg[target] then return "split_item" end
    end
    -- The saw and knife also pass other item types into AC_Splitter.TrySplitItem.
    -- Its money and seed branches operate independently of ParentClassCanSplit.
    if (tool == "BP_Saw_C" or tool == "BP_CookingKnife_C")
        and (currencies[target] or seedBags[target] or decorativeSeeds[target]) then
        return "split_item"
    end
end

local function valid(o) return o and o:IsValid() end
local function className(o)
    if valid(o) then return o:GetClass():GetFName():ToString() end
end

local function liveItem(o)
    return valid(o) and not o:IsActorBeingDestroyed() and o.SpawnType == 0 and o["PaidFor?"]
end

local function charged(actor, amount)
    return actor.CurrentLiquidType >= 1 and actor.CurrentLiquidType <= 6
        and amount > 0 and amount <= 3.40282347e38
end

recipes.pourTargets={BP_Crucible_C="BP_Mould_C",BP_CookingPot_C="BP_EmptySoupBowl_C"}
function recipes.receiverBelow(tool)
    local receiver=recipes.pourTargets[className(tool)]
    if not receiver then return end
    local system = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
    local p = tool:K2_GetActorLocation()
    local start = {X=p.X, Y=p.Y, Z=p.Z}
    local finish = {X=p.X, Y=p.Y, Z=p.Z-200}
    local hit = {}
    local color = {R=0, G=0, B=0, A=1}
    if system:LineTraceSingle(tool, start, finish, 0, false, {}, 0, hit, true, color, color, 0) then
        local actor = hit.Actor and hit.Actor:Get()
        if className(actor) == receiver then return actor end
    end
end

local function canSplit(target, class)
    if currencies[class] then return target.Amount >= 2 and target.Weight >= 0.6 end
    if seedBags[class] or decorativeSeeds[class] then return target.Stacks >= 2 end
    if cutVeg[class] then return target.Weight >= 2 end
    return target.Weight >= 0.6
end

-- GrindGem derives an inventory controller from UncutGem.BeingCarriedBy. A
-- remote hand has no such controller on the host. Reproduce its native actor
-- construction here so we can return the exact result to that hand.
local function grind(raw, wheel, rawClass)
    if not liveItem(raw) or valid(raw.BeingCarriedBy) or valid(raw.BeingStoredBy)
        or not wheel["PlacedDown?"] then return false, "grinder not ready" end
    local weight = raw.Weight
    if not (weight >= 0 and weight <= 3.40282347e38) then return false, "invalid gem weight" end
    local name = rawClass:gsub("^BP_Uncut", "BP_Gem")
    local path = "/Game/WorldObj/Items/Resources/" .. name:sub(1,-3) .. "." .. name
    local cls = FindObject("BlueprintGeneratedClass",name)
    if not valid(cls) then cls = LoadAsset(path) end
    if not valid(cls) or cls:GetFName():ToString() ~= name then return false, "missing polished gem" end

    -- Leave an unclaimed result beside the wheel, within reach of the operator.
    local center = wheel:K2_GetActorLocation()
    local product = wheel:GetWorld():SpawnActor(cls,
        {X=center.X+65,Y=center.Y,Z=center.Z+60}, {Pitch=0,Yaw=0,Roll=0})
    if not valid(product) then return false, "gem spawn failed" end
    local ok = pcall(function()
        product.Weight = weight
        product:SetResourceSize()
    end)
    if not ok or product.Weight ~= weight then
        if valid(product) then product:K2_DestroyActor() end
        return false, "gem initialization failed"
    end
    if not pcall(function() raw:K2_DestroyActor() end) then
        product:K2_DestroyActor()
        return false, "raw gem could not be consumed"
    end
    -- SpinWheel handles the native sound, animation and tracked action. Once
    -- the source has been consumed the product must always reach the item map.
    pcall(function() wheel:SpinWheel() end)
    return true, nil, product
end

function recipes.perform(verb, tool, target, controller, peer)
    if not liveItem(target) or not valid(controller) then return false, "invalid target" end
    local class = className(target)
    local toolClass = className(tool)
    if not verb or recipes.match(toolClass, class) ~= verb then return false, "wrong tool or target" end
    if verb == "grind_gem" then return grind(tool,target,toolClass) end
    if verb == "cast_smelter" then
        if not target["PlacedDown?"] or not target["CanUse?"] or not charged(target, target.OreContent) then
            return false, "smelter not ready"
        end
        -- The stationary smelter ignores the carried-item and instigator pins.
        target:LMBDownIsTarget(target.Pot, controller.CarryingItem, controller)
    else
        if not liveItem(tool) or not tool["CanUse?"] then return false, "tool not ready" end
        if verb == "cast_crucible" then
            if not charged(tool, tool.TotalOreContentSize) or not valid(target.BarSpawnPoint) then
                return false, "crucible not ready"
            end
            tool:SpawnBar(target)
        else
            if verb=="pour_soup" and #tool.SoupContents==0 then return false,"empty cooking pot" end
            if verb == "hammer_anvil" and not target["PlacedDown?"] then return false, "unplaced anvil" end
            if verb == "split_item" and not canSplit(target, class) then return false, "stack too small" end
            if verb == "cut_veg" and not valid(target.CutClass) then return false, "missing cut class" end
            -- These implementations use the hit actor and their own components.
            -- They do not read the supplied controller's inventory or crosshair.
            local p = target:K2_GetActorLocation()
            local location = {X=p.X, Y=p.Y, Z=p.Z}
            if verb == "split_item" and (cutVeg[class] or currencies[class] or seedBags[class] or decorativeSeeds[class]) then
                -- AC_Splitter spawns this second half at the operator's PlayerHand.
                -- Point it at the peer's co-op pawn for this synchronous call.
                local original = tool.BeingCarriedBy
                if valid(original) or not valid(peer) or not valid(peer.PlayerHand) then
                    return false, "missing remote hand"
                end
                tool.BeingCarriedBy = peer
                local ok,err = pcall(function() tool:LMBDownWhileCarrying(controller,target,location,{}) end)
                tool.BeingCarriedBy = original
                if not ok then error(err) end
            else
                tool:LMBDownWhileCarrying(controller,target,location,{})
            end
        end
    end
    return true
end

return recipes
