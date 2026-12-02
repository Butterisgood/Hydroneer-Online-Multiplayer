local actions=require("../HydroMultiplayer/Scripts/ContainerActions")
local inbox,outbox={},{}
local function take(name)
    local value=inbox[name]
    inbox[name]=nil
    return value
end
local function publish(name,value) outbox[name]=value end
local host=actions("A",take,publish,{},{})
local guest=actions("B",take,publish,{},{})

guest.craft(7,0,"cast_smelter")
local first=outbox["action.out"]
guest.craft(8,3,"cast_crucible")
assert(outbox["action.out"]==first)
local calls=0
local function cast(verb,id,tool)
    calls+=1
    assert(verb=="cast_smelter" and id==7 and tool==0)
    return "applied"
end
inbox["action.in"]=first
host.host(nil,1,cast)
inbox["action.in"]=first
host.host(nil,2,cast)
assert(calls==1 and host.ack==1)
guest.accept(host.ack)
guest.observe(nil,2)
assert(outbox["action.out"]=="2 8 3 craft cast_crucible")

-- The guest's carried item and its click may arrive on different streams.
inbox["action.in"]=outbox["action.out"]
host.host(nil,3,function() return "wait" end)
assert(host.ack==1)
host.host(nil,4,function(verb,id,tool)
    assert(verb=="cast_crucible" and id==8 and tool==3)
    return "applied"
end)
assert(host.ack==2)
guest.accept(2)
assert(not guest.pending(8))

-- Even if a native handler raised after consuming stock, it cannot be retried.
inbox["action.in"]="3 8 3 craft cast_crucible"
host.host(nil,5,function() error("native failure after debit") end)
assert(host.ack==3 and string.find(outbox["craft-error.txt"],"native failure",1,true))
inbox["action.in"]="3 8 3 craft cast_crucible"
host.host(nil,6,function() calls+=10 end)
assert(calls==1)

-- A missing held item cannot stall later operations forever.
inbox["action.in"]="4 8 3 craft cast_crucible"
for tick=7,19 do host.host(nil,tick,function() return "wait" end) end
assert(host.ack==4)
host=actions("A",take,publish,{},{})
guest=actions("B",take,publish,{},{})
guest.station("forge","BP_IcehelmMasterwork_2")
local forge=outbox["action.out"]
guest.station("checkout","BP_BuyingStore2_5")
assert(outbox["action.out"]==forge)
local activations=0
local function operate(verb,id,tool,station)
    assert(id==0 and tool==0)
    activations+=1
    if activations==1 then assert(verb=="forge" and station=="BP_IcehelmMasterwork_2")
    else assert(verb=="checkout" and station=="BP_BuyingStore2_5") end
    return "applied"
end
for tick=1,2 do
    inbox["action.in"]=forge
    host.host(nil,tick,operate)
end
assert(host.ack==1 and activations==1)
guest.accept(host.ack)
guest.observe(nil,2)
inbox["action.in"]=outbox["action.out"]
host.host(nil,3,operate)
assert(host.ack==2 and activations==2)
print("Craft and station action ordering, duplicate delivery, failure and carry-race regression passed")
