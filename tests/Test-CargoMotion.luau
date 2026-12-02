-- Run from the mod workspace with luau tests/Test-CargoMotion.luau.
local motion = require("../HydroMultiplayer/Scripts/CargoMotion")
local items = {}
local advances = 0
local last = {}
local actor = {
    IsValid=function() return true end,
    K2_GetActorLocation=function() return {X=0,Y=0,Z=0} end,
}
local stage = motion(function(rec, pose)
    if last[rec] and pose[1] > last[rec] then advances += 1 end
    last[rec] = pose[1]
end)
stage.viewer({0,0,0})
for id=1,800 do
    items[id] = {actor=actor, reference=true}
end
-- The near and far belts share a frame clock, but their item samples arrive
-- at different intervals. A one-second gap used to reset every far track.
for frame=0,240 do
    local now=frame/30
    stage.clock(now,now+20)
    for id,rec in ipairs(items) do
        local period=id<=40 and 4 or 30
        if frame%period==id%period then
            stage.push(rec,{now*50,id<=40 and 0 or 1050,0,0,0,0},now)
        end
    end
    stage.render(now+20)
end
assert(stage.stats():match("resets=0"),stage.stats())
assert(advances>12000,stage.stats())
assert(last[items[800]]>290, "distant cargo stopped")
local held=items[1]
stage.remove(held)
local before=last[held]
stage.render(28.25)
assert(last[held]==before,"held item moved on the belt")
print(stage.stats())
