-- Vehicle shop enum values for the stock driveable Blueprints.
local variants={
    BP_HydroTruck_C=0, BP_HydroTruck_MK2_C=1, BP_HydroQuad_C=4, BP_HydroRoller_C=5,
    BP_HydroCropper_C=6, BP_HydroMole_C=7, BP_HydroProspector_C=8,
    BP_HydroHauler_C=9, BP_HydroTruck_Lava_C=10, BP_HydroBike_C=11,
    BP_HydroThaw_C=13,
}
local function alive(actor)
    return actor and actor:IsValid() and not actor:IsActorBeingDestroyed()
end
local function pose(actor)
    local p,r=actor:K2_GetActorLocation(),actor:K2_GetActorRotation()
    return {p.X,p.Y,p.Z,r.Pitch,r.Yaw,r.Roll}
end
local function spawn(c,class,transform,paint)
    local vehicleType=variants[class]
    if not vehicleType then return end
    local world=c:GetWorld():GetAddress()
    local shop
    for _,candidate in ipairs(FindAllOf("BP_VehicleStore_C") or {}) do
        if alive(candidate) and candidate:GetWorld():GetAddress()==world then shop=candidate; break end
    end
    if not shop then return end
    local existing={}
    for _,actor in ipairs(FindAllOf(class) or {}) do
        if alive(actor) then existing[actor:GetAddress()]=true end
    end
    local original=shop.Vehicle
    shop.Vehicle=vehicleType
    local ok=pcall(function() shop:SpawnVehicle() end)
    shop.Vehicle=original
    if not ok then return end
    for _,actor in ipairs(FindAllOf(class) or {}) do
        if alive(actor) and not existing[actor:GetAddress()] and actor:GetWorld():GetAddress()==world
            and actor:GetClass():GetFName():ToString()==class then
            if class=="BP_HydroTruck_MK2_C" and paint and actor.Paint~=paint then
                actor.Paint=paint
                actor:ActorLoaded()
            end
            actor:K2_SetActorLocationAndRotation({X=transform[1],Y=transform[2],Z=transform[3]},
                {Pitch=transform[4],Yaw=transform[5],Roll=transform[6]},false,{},true)
            return actor
        end
    end
end
return {variants=variants,alive=alive,pose=pose,spawn=spawn}
