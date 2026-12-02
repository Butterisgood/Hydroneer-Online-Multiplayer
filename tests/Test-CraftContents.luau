-- Run with the Luau CLI in the playtest project.
local state=require("../HydroMultiplayer/Scripts/ItemContents")
local function check(item,class,token)
    local before=state.read(item,class)
    assert(state.readCarry(item,class)=="-")
    state.applyCarry(item,class,token)
    assert(state.read(item,class)==before,"carry intent changed "..class)
    state.apply(item,class,token)
    assert(state.read(item,class)==token,class.." failed to mirror "..token)
    state.apply(item,class,"-")
    assert(state.read(item,class)==token,"old protocol erased "..class)
end
local crucible={CurrentLiquidType=0,TotalOreContentSize=0,WorkingOnType=0,AC_Heat={Heat=0},updates=0}
function crucible:UpdateVisuals() self.updates+=1 end
check(crucible,"BP_Crucible_C","M2,13.375,2,97.5")
state.apply(crucible,"BP_Crucible_C","M2,1e300,2,0")
state.apply(crucible,"BP_Crucible_C","M8,0,0,0")
state.apply(crucible,"BP_Crucible_C","M2,13.375,2,97.5")
assert(crucible.updates==1)
check(crucible,"BP_Crucible_C","M0,0,0,25")
local smelter={CurrentLiquidType=0,OreContent=0,heights=0}
function smelter:SetNewLiquidType(k,amount) self.CurrentLiquidType,self.OreContent=k,amount end
function smelter:SetLiquidHeight() self.heights+=1 end
check(smelter,"BP_Smelter_C","M6,800.25")
check(smelter,"BP_Smelter_C","M0,0")
assert(smelter.heights==2)
local bar={AC_Heat={Heat=0},HeatUpdated=function(self,h) self.visual=h end}
check(bar,"BP_BarIron_C","H20")
assert(bar.visual==20)
local fish={Type=0,AC_Heat={Heat=0},LoadFishType=function(self) self.meshType=self.Type end,
    HeatUpdated=function(self,h) self.visualHeat=h end}
check(fish,"BP_CaughtFish_C","F12,32.5")
assert(fish.meshType==12 and fish.visualHeat==32.5)
state.apply(fish,"BP_CaughtFish_C","F14,0")
assert(fish.Type==12 and fish.AC_Heat.Heat==32.5)
local stack={Amount=0,Stacks=0,CheckForCostumeChange=function(self) self.display=self.Amount end,
    SetStackMaterial=function(self) self.display=self.Stacks end}
check(stack,"BP_ScoutGuildToken_C","N1500")
assert(stack.display==1500)
check(stack,"BP_DecSeedBirch_C","N3")
state.apply(stack,"BP_DecSeedBirch_C","N2147483648")
assert(stack.display==3)
check({AnvilType=0},"BP_Anvil_C","A5")

local function object(name)
    return {IsValid=function() return true end,GetFName=function()
        return {ToString=function() return name end}
    end}
end
local resource="Resource_3_CDB91F804F0CE0577D10B3BF85DC6D96"
local weight="Weight_9_E0392D0F418E30BE21013C98B25D0507"
local property=object("CraftedMaterials")
function property:ContainerPtrToValuePtr(item) return item end
function property:ImportText(text,item,flags,owner)
    assert(item==owner and flags==0)
    item.CraftedMaterials={}
    function item.CraftedMaterials:Empty() table.clear(self) end
    local format=resource.."=BlueprintGeneratedClass'/Game/WorldObj/Items/Resources/(BP_%w+)%.(BP_%w+_C)',"..weight.."=([^%)]+)"
    for package,class,amount in text:gmatch(format) do
        assert(package.."_C"==class)
        table.insert(item.CraftedMaterials,{[resource]=object(class),[weight]=tonumber(amount)})
    end
end
local base=object("BP_ParentCraftedResource_C")
function base:ForEachProperty(fn) fn(property) end
local env=getfenv(state.apply)
env.FindObject=function(_,name) assert(name=="BP_ParentCraftedResource_C") return base end
env.StaticFindObject=function(path) return object(assert(path:match("%.([%w_]+)$"))) end
local mesh={slots={}}
function mesh:GetMaterial(index) return self.slots[index] or {IsValid=function() return false end} end
function mesh:SetMaterial(index,mat) self.slots[index]=mat end
local ring={CraftedMaterials={},StaticMesh=mesh,IsA=function(_,cls) return cls==base end,
    SetRingMesh=function(self) self.gem=true end,UpdateDescription=function(self) self.label=true end}
local ringState="RBP_BarIron_C:8.5:M_Crafted_Ring_Iron,BP_GemRuby_C:2.25:M_Crafted_Ring_Gold"
check(ring,"BP_CraftedRing_C",ringState)
assert(ring.gem and ring.label and #ring.CraftedMaterials==2)
for _,invalid in ipairs({"RBP_Coin_C:1:-","RBP_BarIron_C:1e999:-",ringState..",",ringState..","..ringState:sub(2)}) do
    state.apply(ring,"BP_CraftedRing_C",invalid)
    assert(state.read(ring,"BP_CraftedRing_C")==ringState)
end
check(ring,"BP_CraftedRing_C","R")
assert(#ring.CraftedMaterials==0)
local recipes=require("../HydroMultiplayer/Scripts/CraftRecipes")
local function actor(name)
    local cls=object(name)
    return {IsValid=function() return true end,GetClass=function() return cls end,
        K2_GetActorLocation=function() return {X=100,Y=200,Z=300} end}
end
local receiver=actor("BP_EmptySoupBowl_C")
local tool=actor("BP_CookingPot_C")
getfenv(recipes.receiverBelow).StaticFindObject=function()
    return {LineTraceSingle=function(_,source,start,finish,channel,complex,ignore,draw,hit,ignoreSelf)
        assert(source==tool and channel==0 and not complex and ignoreSelf)
        assert(start.X==finish.X and start.Y==finish.Y and start.Z-finish.Z==200)
        hit.Actor={Get=function() return receiver end}
        return true
    end}
end
assert(recipes.receiverBelow(tool)==receiver)
assert(recipes.match("BP_CookingPot_C","BP_EmptySoupBowl_C")=="pour_soup")
receiver=actor("BP_Mould_C")
assert(recipes.receiverBelow(tool)==nil)
tool=actor("BP_Crucible_C")
assert(recipes.receiverBelow(tool)==receiver)
print("Host-owned crafting contents and ordered recipe regression passed")
