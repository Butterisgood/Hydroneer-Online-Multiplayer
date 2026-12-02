local make=require("../HydroMultiplayer/Scripts/LogicControls")
local hooks={}
local empty={IsValid=function() return false end}
local now=0
local globals={}
setfenv(make,setmetatable({
    _G=globals,
    os={clock=function() return now end},
    StaticFindObject=function() return {Owner=empty} end,
    RegisterHook=function(path,callback) hooks[path]=callback end,
},{__index=getfenv(make)}))
local function component(name,address)
    return {
        IsValid=function() return true end,
        GetAddress=function() return address end,
        GetFName=function() return {ToString=function() return name end} end,
        K2_SetRelativeRotation=function(self,rotation) self.roll=rotation.Roll end,
    }
end
local function create(seat)
    local tracked,addresses={},{}
    local controller=component("controller",100)
    local side={signals={},outbox={}}
    side.module=make(seat,function()
        local wire=side.inbox
        side.inbox=nil
        return wire
    end,function(key,value) side.outbox[key]=value end,tracked,addresses,function() return true end)
    for id,cls in ipairs({"BP_LogicLever_C","BP_LogicKeypad_C"}) do
        local a=component(cls,id)
        a.Logic,a["CanUse?"],a.Usable="",true,true
        a["PlacedDown?"],a["PaidFor?"]=true,true
        a.K2_GetActorLocation=function() return {X=0,Y=0,Z=0} end
        a.UpdateText=function(self) self.display=self.Logic end
        for index,name in ipairs({"0","1","2","Clear","Enter","Lever"}) do a[name]=component(name,10+index) end
        a.LMBDownIsTarget=function(self,hit,held,who)
            assert(held==empty and who==controller)
            local key=hit:GetFName():ToString()
            if key=="Lever" then self["CanUse?"]=false
            elseif key=="Enter" then table.insert(side.signals,self.Logic)
            elseif key=="Clear" then self.Logic=""
            else self.Logic=self.Logic..key end
        end
        tracked[id]={actor=a,class=cls,asset=cls}
        addresses[id]=id
        side.module.register(id,tracked[id])
        side[id]=a
    end
    side.peer=component("peer",124)
    side.peer.K2_GetActorLocation=function() return {X=0,Y=0,Z=0} end
    function side.tick() now+=0.1; side.module.tick(controller,side.peer) end
    function side.click(id,key)
        local r=tracked[id]
        local function arg(a) return {get=function() return a end} end
        hooks[r.asset..":LMBDownIsTarget"](arg(r.actor),arg(r.actor[key]),arg(empty),arg(controller))
    end
    return side
end
local host,guest=create("A"),create("B")
local function sync()
    host.inbox=guest.outbox["logic.out"]
    host.tick()
    guest.inbox=host.outbox["logic.out"]
    guest.tick()
end
sync()
assert(guest[2].Usable==false and guest[1]["CanUse?"]==false)
guest.click(2,"0"); guest.click(2,"1"); guest.click(2,"Enter")
for _=1,8 do sync() end
assert(host[2].Logic=="01" and guest[2].display=="01")
assert(#host.signals==1 and host.signals[1]=="01" and #guest.signals==0)
guest.click(2,"Clear"); guest.click(1,"Lever"); guest.click(1,"Lever")
for _=1,5 do sync() end
assert(host[2].Logic=="" and guest[2].display=="")
assert(host[1]["CanUse?"]==false)
-- The native lever commits on animation completion. A second queued guest
-- click may start only after the host has finished the previous one.
host[1].Logic="1"; host[1]["CanUse?"]=true
for _=1,4 do sync() end
assert(host[1]["CanUse?"]==false and guest[1].Lever.roll==90)
host[1].Logic="0"; host[1]["CanUse?"]=true
sync()
assert(guest[1].Lever.roll==0)
-- A host-local edit also replicates, and a late older snapshot cannot undo it.
local old=host.outbox["logic.out"]
host[2].Logic="22"; sync()
guest.inbox=old; guest.tick()
assert(guest[2].display=="22")
host.peer.K2_GetActorLocation=function() return {X=2000,Y=0,Z=0} end
guest.click(2,"Enter")
for _=1,5 do sync() end
assert(#host.signals==1)
guest.module.release()
assert(guest[1]["CanUse?"] and guest[2].Usable)
print("Lever cooldown, keypad ordering, leading zeroes, duplicate submit, range and display replication passed")

local multi=create("A")
local roster={"2","3"}
local incoming={["2"]="Q 10 1 2 1",["3"]="Q 11 1 2 2"}
local sent={}
globals.HydroPeers={ids=function() return roster end,pose=function() return multi.peer end,
    take=function(id) local wire=incoming[id]; incoming[id]=nil; return wire end,
    publish=function(id,channel,wire) assert(channel=="logic.out"); sent[id]=wire end}
multi.tick()
assert(multi[2].Logic=="12" and sent["2"]:match("^S %d+ 1;") and sent["3"]:match("^S %d+ 1;"))
incoming["2"],incoming["3"]="Q 12 1 2 1","Q 13 2 2 Enter"
multi.tick()
assert(#multi.signals==1 and multi.signals[1]=="12" and sent["2"]:match("^S %d+ 1;") and sent["3"]:match("^S %d+ 2;"))
roster={"3","4"}
incoming["4"]="Q 14 1 2 Clear"
multi.tick()
assert(multi[2].Logic=="" and sent["4"]:match("^S %d+ 1;"))
print("Simultaneous guest keypad actions, individual acknowledgements and late join passed")
