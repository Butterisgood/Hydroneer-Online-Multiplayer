-- Cast physics and bite timers belong to the angler's rod. The remote hand
-- already has a rod with the native bobber mesh and both cable attachments.
local function valid(o) return o and o:IsValid() end
local function capture(rod)
    local mesh=rod.Bobber
    if not rod["CastOut?"] or not valid(mesh) or not mesh:IsVisible() then return "" end
    local p,r=mesh:K2_GetComponentLocation(),mesh:K2_GetComponentRotation()
    return string.format("|%.1f,%.1f,%.1f,%.1f,%.1f,%.1f,%d",p.X,p.Y,p.Z,r.Pitch,r.Yaw,r.Roll,
        rod.FishingWire2:IsVisible() and 1 or 0)
end
local function decode(token)
    if not token or #token>100 then return end
    local coords,submerged=token:match("^|([%d.,%-]+),([01])$")
    if not coords then return end
    local values={}
    for num in (coords..","):gmatch("([^,]*),") do
        local n=tonumber(num)
        if not n or math.abs(n)>1e7 or #values>=6 then return end
        values[#values+1]=n
    end
    if #values==6 then
        return {pos={X=values[1],Y=values[2],Z=values[3]},rot={Pitch=values[4],Yaw=values[5],Roll=values[6]},
            submerged=submerged=="1"}
    end
end
local function apply(rod,state,previous)
    local mesh=rod.Bobber
    if not valid(mesh) then return end
    if state then
        if not previous then
            mesh:SetCollisionEnabled(0)
            mesh:SetAbsolute(true,true,false)
            mesh:SetVisibility(true,false)
            rod.FishingWire:SetVisibility(true,false)
        end
        mesh:K2_SetWorldLocationAndRotation(state.pos,state.rot,false,{},true)
        if not previous or previous.submerged~=state.submerged then
            rod.FishingWire2:SetVisibility(state.submerged,false)
        end
    elseif previous then
        rod.FishingWire2:SetVisibility(false,false)
        rod.FishingWire:SetVisibility(false,false)
        mesh:SetVisibility(false,false)
        mesh:SetAbsolute(false,false,false)
        mesh:K2_SetRelativeLocationAndRotation({X=0,Y=0,Z=0},{Pitch=0,Yaw=0,Roll=0},false,{},true)
    end
end
return {capture=capture,decode=decode,apply=apply}
