local cleanup=require("../HydroMultiplayer/Scripts/Cleanup")
local function object(id)
    return {IsValid=function() return true end,GetAddress=function() return id end}
end
local world,controller,menu=object(1),object(2),object(3)
controller.OpenUI=menu
function controller:GetWorld() return world end
function menu:GetOwningPlayer() return controller end
local effects={}
local library=object(4)
function library:Create(context,cls,owner)
    assert(context==controller and owner==controller)
    local widget=object(5)
    function widget:GetWorld() return world end
    function widget:ClearResources() table.insert(effects,"raw") end
    function widget:ClearDirt() table.insert(effects,"dirt") end
    return widget
end
local hooks,active={},true
setfenv(cleanup,setmetatable({
    StaticFindObject=function(path)
        return path=="/Script/UMG.Default__WidgetBlueprintLibrary" and library or object(6)
    end,
    RegisterHook=function(path,hook) hooks[path:match(":(.+)$")]=hook end,
},{__index=getfenv(cleanup)}))
local function endpoint(seat)
    local messages={}
    return cleanup(seat,function(name)
        local value=messages[name]
        messages[name]=nil
        return value
    end,function(name,value) messages[name]=value end,function() return active end),messages
end
local host,h=endpoint("A")
local guest,g=endpoint("B")
host.tick(controller,50)
g["cleanup.in"]=h["cleanup.out"]
guest.tick(controller)
assert(guest.allowSnapshot(nil) and guest.allowSnapshot(50))
local ctx={get=function() return menu end}
hooks.ClearDirt(ctx)
local first=g["cleanup.out"]
hooks.ClearResources(ctx)
assert(first==g["cleanup.out"])
assert(not guest.allowSnapshot(51) and not guest.allowSnapshot(nil))
h["cleanup.in"]=first:gsub("^clear [^ ]+", "clear dead")
assert(not host.tick(controller,50) and #effects==0)
h["cleanup.in"]=first
assert(host.tick(controller,50) and effects[1]=="dirt")
h["cleanup.in"]=first
assert(not host.tick(controller,51) and #effects==1)
g["cleanup.in"]=h["cleanup.out"]
guest.tick(controller)
assert(not guest.allowSnapshot(51) and first~=g["cleanup.out"])
h["cleanup.in"]=g["cleanup.out"]
assert(host.tick(controller,51) and effects[2]=="raw")
g["cleanup.in"]=h["cleanup.out"]
guest.tick(controller)
assert(not guest.allowSnapshot(nil) and not guest.allowSnapshot(51))
assert(guest.allowSnapshot(52) and guest.allowSnapshot(nil))
-- A foreign menu or a disconnected game cannot enqueue a clear.
local last=g["cleanup.out"]
controller.OpenUI=object(99)
hooks.ClearDirt(ctx)
controller.OpenUI=menu
active=false
hooks.ClearResources(ctx)
assert(g["cleanup.out"]==last and guest.allowSnapshot(nil))
print("Passed confirmed cleanup, current-world ownership, duplicate requests, ordering and post-cleanup snapshot fence.")
