return function(op,c)
    local scripts=os.getenv("HYDRONEER_MOD_SCRIPTS")
    local catalog=dofile(scripts.."/VehicleCatalog.lua")
    local name=op:match("^[a-z]+ (BP_Hydro[%w_]+)$")
    local mode=op:match("^[a-z]+")
    local char=c["Game Character"]
    if mode=="inspect" then
        local rows={}
        for _,shop in ipairs(FindAllOf("BP_VehicleStore_C") or {}) do
            if catalog.alive(shop) then rows[#rows+1]="shop "..shop.Vehicle.." "..shop:GetFName():ToString() end
        end
        for _,actor in ipairs(FindAllOf("BP_ParentVehicle_C") or {}) do
            if catalog.alive(actor) then
                rows[#rows+1]=actor:GetClass():GetFName():ToString().." "..table.concat(catalog.pose(actor)," ")
            end
        end
        return table.concat(rows,"\n")
    end
    if mode=="spawn" then
        local p=char:K2_GetActorLocation()
        local vehicle=assert(catalog.spawn(c,name,{p.X+750,p.Y+250,p.Z+125,0,0,0}),"Shop did not spawn "..tostring(name))
        return table.concat(catalog.pose(vehicle)," ")
    end
    if mode=="exit" then
        if c.CurrentVehicle:IsValid() then c:ExitVehicle(c.CurrentVehicle) end
        return "ok"
    end
    local p=char:K2_GetActorLocation()
    local vehicle,best
    for _,candidate in ipairs(FindAllOf(name) or {}) do
        if catalog.alive(candidate) and candidate:GetClass():GetFName():ToString()==name then
            local a=catalog.pose(candidate)
            local d=(a[1]-p.X)^2+(a[2]-p.Y)^2+(a[3]-p.Z)^2
            if not best or d<best then best,vehicle=d,candidate end
        end
    end
    assert(vehicle,"Vehicle missing: "..tostring(name))
    if mode=="enter" then
        c:EnterNewVehicle(vehicle)
    elseif mode=="move" then
        assert(c.Pawn:GetAddress()==vehicle:GetAddress(),"Vehicle is not locally driven")
        local a=catalog.pose(vehicle)
        vehicle:K2_SetActorLocationAndRotation({X=a[1]+350,Y=a[2]+60,Z=a[3]+30},
            {Pitch=a[4],Yaw=a[5]+25,Roll=a[6]},false,{},true)
    end
    local a=catalog.pose(vehicle)
    local seat=vehicle.PlayerCharacter
    return string.format("%.2f %.2f %.2f %.2f %s %s",a[1],a[2],a[3],a[5],
        tostring(c.Pawn:GetAddress()==vehicle:GetAddress()),tostring(seat:IsValid() and seat:GetAddress()~=char:GetAddress()))
end
