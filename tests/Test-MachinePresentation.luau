local make=require("../HydroMultiplayer/Scripts/MachinePresentation")
local makeBelts=require("../HydroMultiplayer/Scripts/ConveyorPresentation")
setfenv(makeBelts,setmetatable({FName=function(name) return name end},{__index=getfenv(makeBelts)}))
local now=0
local function object(label,address)
    return {IsValid=function() return true end,GetAddress=function() return address end,
        GetFName=function() return {ToString=function() return label end} end}
end
local empty={IsValid=function() return false end}
local pistonCurve=object("C_Mov_CompressorPiston",600)
local hook
setfenv(make,setmetatable({
    os={clock=function() return now end},
    StaticFindObject=function(path)
        if path:find("Default__Actor",1,true) then return {Owner=empty} end
        if path:find("KismetSystemLibrary",1,true) then
            return {K2_IsTimerActive=function(_,a) return a.spinning end}
        end
        if path:match("C_Mov_CompressorPiston$") then return pistonCurve end
        error(path)
    end,
    RegisterHook=function(_,fn) hook=fn end,
},{__index=getfenv(make)}))
local wire,ack
local function seat(name)
    local s={tracked={},addresses={}}
    s.mod=make(name,function() if name=="A" then return ack else return wire end end,
        function(_,data) if name=="A" then wire=data else ack=data end end,s.tracked,s.addresses,function() return true end,
        makeBelts(name,s.tracked))
    function s:add(id,class)
        local a=object(class,id)
        a["PlacedDown?"]=true
        local rec={class=class,actor=a}
        self.tracked[id],self.addresses[id]=rec,id
        self.mod.register(id,rec)
        return a
    end
    return s
end
local host,guest=seat("A"),seat("B")
local function step()
    now+=0.11
    host.mod.tick()
    guest.mod.tick()
end
local function harvester(s)
    local a=s:add(1,"BP_HarvesterT1_C")
    a.spinning=false
    a.ToggleHarvester=function(self,on) self.spinning=on end
    return a
end
local function compressor(s)
    local a=s:add(2,"BP_LogicCompressor_C")
    local t={active=false,pos=0}
    t.GetPlaybackPosition=function(self) return self.pos end
    t.IsPlaying=function(self) return self.active end
    t.IsValid=function() return true end
    t.GetTimelineLength=function() return 1 end
    t.SetPlaybackPosition=function(self,pos,events,update) assert(not events and update); self.pos=pos end
    t.Play=function(self) self.active=true end
    t.Stop=function(self) self.active=false end
    a.DoorMovement=t
    a.Piston=object("Piston",200)
    a.AC_Animator=object("AC_Animator",201)
    a.AC_Animator.GetOwner=function() return a end
    a.AC_Animator.PlayAnimation=function(_,duration,mesh,move,rot,optimized)
        assert(duration==1 and mesh==a.Piston and move==pistonCurve and rot==empty and not optimized)
        a.pulses=(a.pulses or 0)+1
    end
    return a
end
local function arg(x) return {get=function() return x end} end
local h,m=harvester(host),compressor(host)
h.spinning=true
m.DoorMovement.pos,m.DoorMovement.active=0.33,true
hook(arg(m.AC_Animator),arg(1),arg(m.Piston),arg(pistonCurve),arg(empty),arg(false))
step() -- network state can arrive before the guest's item-ID assignment
local g,c=harvester(guest),compressor(guest)
step()
assert(g.spinning and c.DoorMovement.active and c.DoorMovement.pos==0.33 and c.pulses==1)
step()
assert(c.pulses==1,"duplicate packet restarted a stroke")
local old=wire
h.spinning=false
m["PlacedDown?"]=false
step()
assert(not g.spinning and not c.DoorMovement.active and c.DoorMovement.pos==0)
wire=old
now+=0.12
guest.mod.tick()
assert(not g.spinning and c.pulses==1,"stale snapshot rewound the machine")
local function belt(s)
    local a=s:add(3,"BP_ConveyorStraight_C")
    a.BeltPressure=0
    a.BeltMaterial={rate=0,IsValid=function() return true end,
        K2_GetScalarParameterValue=function(self,key) assert(key=="SpeedX"); return self.rate end,
        SetScalarParameterValue=function(self,key,value) assert(key=="SpeedX"); self.rate=value end}
    return a
end
local hb,gb=belt(host),belt(guest)
hb.BeltMaterial.rate=0.5
step()
assert(gb.BeltMaterial.rate==0.5 and gb.BeltPressure==0)
hb.BeltMaterial.rate=0.725
step()
assert(gb.BeltMaterial.rate==0.725)
hb.BeltMaterial.rate=0
step()
assert(gb.BeltMaterial.rate==0,"omitted belt did not stop")
hb.BeltMaterial.rate=0.25
now+=0.11
host.mod.tick() -- guest misses the original belt update
h.spinning=true
now+=0.11
host.mod.tick()
assert(wire:find("|",1,true),"newer motor state discarded an unacknowledged belt update")
guest.mod.tick()
assert(gb.BeltMaterial.rate==0.25)
h.spinning=false
step()
assert(not wire:find("|",1,true),"acknowledged belt data repeated in a motor update")
guest.mod.release()
host.mod.release()
print("Machine motor start/stop, late ID binding, compressor phase, pulse deduplication and pickup passed")
