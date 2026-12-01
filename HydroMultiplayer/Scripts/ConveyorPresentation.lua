-- ParentConveyor.ChangeBeltSpeed sets BeltMaterial.SpeedX to BeltPressure/250.
-- The same graph changes item motion, so guests write only the material scalar.
local models={BP_ConveyorStraight_C=true,BP_ConveyorLeft_C=true,BP_ConveyorRight_C=true,
    BP_ConveyorVertical_C=true,BP_ConveyorSplitter_C=true,BP_ConveyorSplitter_Alt_C=true}
return function(seat,tracked)
    local belts,states={},{}
    local cursor,nextKeyframe=1,0
    local revision,acknowledged,cached=0,0,nil
    local speed=FName("SpeedX")
    local host=seat=="A"
    local received=false
    local function valid(a) return a and a:IsValid() end
    local function register(id,rec)
        if models[rec.class] then belts[#belts+1]={id=id,rec=rec} end
    end
    local function read(body)
        local rev,rows=body:match("^(%d+):(.*)$")
        rev=tonumber(rev)
        if not rev or rev<revision then return end
        if received and rev==revision then return "B "..rev end
        local fresh={}
        for id,value in rows:gmatch("(%d+)=(%d+);") do
            value=tonumber(value)
            if value>0 and value<=10000000 then fresh[tonumber(id)]=value end
        end
        states,received,revision=fresh,true,rev
        return "B "..rev
    end
    local function acknowledge(message)
        if message and tonumber(message:match("^B (%d+)$"))==revision then acknowledged=revision end
    end
    local function payload(keyframe)
        if keyframe or acknowledged<revision then return cached end
        return ""
    end
    local function tick(now)
        local dirty=false
        -- Bound reflected calls independently of how many belts the save holds.
        for _=1,math.min(#belts,24) do
            if cursor>#belts then cursor=1 end
            local entry=belts[cursor]
            if not entry then break end
            local id,rec=entry.id,entry.rec
            local a=rec.actor
            if tracked[id]~=rec or not valid(a) then
                belts[cursor]=belts[#belts]
                belts[#belts]=nil
                if host and states[id] and not tracked[id] then states[id],dirty=nil,true end
            else
                cursor=cursor+1
                local placed=a["PlacedDown?"]
                local mat=a.BeltMaterial
                if host and not placed and states[id] then states[id],dirty=nil,true end
                if (host or received) and valid(mat) then
                    local current=mat:K2_GetScalarParameterValue(speed)
                    if host then
                        local value=placed and current>0 and math.min(10000000,math.floor(current*10000+0.5)) or 0
                        if (states[id] or 0)~=value then
                            states[id]=value>0 and value or nil
                            dirty=true
                        end
                    elseif placed or entry.changed then
                        local value=placed and (states[id] or 0)/10000 or 0
                        if math.abs(current-value)>0.00005 then
                            mat:SetScalarParameterValue(speed,value)
                            entry.changed=true
                        end
                        if not placed then entry.changed=nil end
                    end
                end
            end
        end
        if host and (dirty or not cached) then
            revision=revision+1
            local rows={"|",revision,":"}
            for id,value in pairs(states) do rows[#rows+1]=id.."="..value..";" end
            cached=table.concat(rows)
            dirty=true
        end
        if host and (dirty or now>=nextKeyframe) then
            nextKeyframe=now+2
            return true
        end
    end
    local function release()
        if not host then
            for _,entry in ipairs(belts) do
                local rec=entry.rec
                local a=rec.actor
                if entry.changed and tracked[entry.id]==rec and valid(a) and valid(a.BeltMaterial) then
                    a.BeltMaterial:SetScalarParameterValue(speed,a.BeltPressure/250)
                end
            end
        end
        belts,states={},{}
    end
    return {register=register,read=read,acknowledge=acknowledge,payload=payload,tick=tick,release=release}
end
