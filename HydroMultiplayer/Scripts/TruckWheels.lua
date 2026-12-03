-- BP_ParentVehicle uses four scene-component pivots, with the visible static
-- meshes beneath them. The left pivots have a native rest yaw of -180 degrees.
local names={"WheelFL","WheelFR","WheelBL","WheelBR"}
local yaw={-180,0,-180,0}

local function phase(r,restYaw)
    -- A Rotator normalizes pitches beyond 90 degrees by flipping yaw and roll.
    -- Recover a signed full turn around the local axle from the forward vector.
    local pitch=math.rad(r.Pitch)
    return math.deg(math.atan(math.sin(pitch),math.cos(pitch)*math.cos(math.rad(r.Yaw-restYaw))))
end

local function capture(v,body)
    for _,name in ipairs(names) do
        local pivot=v[name]
        if not pivot or not pivot:IsValid() then return end
    end
    for i,name in ipairs(names) do
        local wheel=v[name]
        body[17+i]=phase(wheel.RelativeRotation,yaw[i])
        body[21+i]=wheel.RelativeLocation.Z
    end
end

local function render(v,body,previous)
    if not body[25] then return end
    for i,name in ipairs(names) do
        if not previous or previous[17+i]~=body[17+i] or previous[21+i]~=body[21+i] then
            -- UpdateWheelLocation sets the native pivot to (0,0,-suspension length).
            v[name]:K2_SetRelativeLocationAndRotation({X=0,Y=0,Z=body[21+i]},
                {Pitch=body[17+i],Yaw=yaw[i],Roll=0},false,{},false)
        end
    end
end

return {capture=capture,render=render}
