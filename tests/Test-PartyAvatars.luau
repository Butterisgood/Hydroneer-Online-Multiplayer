local make=require("../HydroMultiplayer/Scripts/PartyAvatars")
local fishing=require("../HydroMultiplayer/Scripts/FishingBobber")
local function newAvatar(_,take,publish,smooth)
    assert(take==nil and publish==nil)
    local actor={}
    return function(_,_,held,pose,look)
        actor.held=held
        if pose then actor.x=pose.loc.X; smooth(actor) end
        actor.look=look or actor.look
    end,function() return actor end,function() actor.gone=true end
end
local function smoother()
    local latest
    return {push=function(a) latest=a end,render=function() if latest then latest.rendered=true end end}
end
setfenv(make,setmetatable({dofile=function(path)
    return path:match("CoopAvatar.lua$") and newAvatar or smoother
end},{__index=getfenv(make)}))
local wire
local party=make("A",function() local raw=wire; wire=nil; return raw end,"scripts",{})
local function update(data)
    wire=data
    party.tick(nil,nil,function(id) return "rod "..id end)
end
local function row(id,seq,x,look)
    local hex=look:gsub(".",function(s) return string.format("%02x",s:byte()) end)
    return string.format("%d~%d %d.00 100.00 0.00 0.00 B walk 10.00 0.00 0.00~%s",id,seq,x,hex)
end
local a=row(3,1,100,"A|B")
local b=row(4,1,750,"B|C|123")
update("P1|"..row(2,1,0,"main")..";"..a..";"..b)
party.render()
assert(not party.actor(2) and party.actor(3).x==100 and party.actor(4).look=="B|C|123")
assert(party.actor(3).held=="rod 3" and party.actor(3).rendered and party.location(4).X==750)
local old=party.actor(3)
update("P1|"..row(3,2,175,"A|B")..";"..b)
update("P1|"..a..";"..b)
assert(party.location(3).X==175 and party.actor(4).x==750)
update("P1|"..b)
assert(old.gone and not party.actor(3) and party.actor(4).x==750)
update("P1|")
assert(not party.actor(4))

local function component()
    return {visible=false,IsValid=function() return true end,IsVisible=function(s) return s.visible end,
        SetVisibility=function(s,v) s.visible=v end,SetCollisionEnabled=function(s,v) s.collision=v end,
        SetAbsolute=function(s,v) s.absolute=v end,
        K2_SetWorldLocationAndRotation=function(s,p,r) s.pos,s.rot=p,r end,
        K2_SetRelativeLocationAndRotation=function(s,p,r) s.pos,s.rot=p,r end,
        K2_GetComponentLocation=function(s) return s.pos end,K2_GetComponentRotation=function(s) return s.rot end}
end
local function rod()
    return {Bobber=component(),FishingWire=component(),FishingWire2=component()}
end
local held,remote=rod(),rod()
held["CastOut?"]=true
held.Bobber:SetVisibility(true)
held.Bobber:K2_SetWorldLocationAndRotation({X=-123.4,Y=6,Z=7},{Pitch=1,Yaw=2,Roll=3})
local flight=fishing.decode(fishing.capture(held))
fishing.apply(remote,flight,nil)
assert(remote.Bobber.visible and remote.FishingWire.visible and not remote.FishingWire2.visible)
assert(remote.Bobber.absolute and remote.Bobber.collision==0 and remote.Bobber.pos.X==-123.4)
held.FishingWire2:SetVisibility(true)
local landed=fishing.decode(fishing.capture(held))
fishing.apply(remote,landed,flight)
assert(remote.FishingWire2.visible and not remote["CastOut?"])
held["CastOut?"]=false
fishing.apply(remote,fishing.decode(fishing.capture(held)),landed)
assert(not remote.Bobber.visible and not remote.FishingWire.visible and not remote.Bobber.absolute)
assert(not fishing.decode("|0,0,0,0,,0,1"))
print("Party join/leave, isolated poses/looks/held items and cast/land/reel visuals passed")
