-- Sample the active digging tool footprint on the game thread. The host orders
-- guest proposals and returns authoritative densities, including conflicts.
return function(seat,take,publish)
    local folder=os.getenv("HYDRONEER_DIAGNOSTICS_DIR")
    local reader=assert(package.loadlib(os.getenv("HYDRONEER_MOD_SCRIPTS").."/VoxelPatchBatch.dll","sample_plot"))
    _G.HydroTerrainReader={get=function() return reader end,set=function(fn) reader=fn end}
    local data=StaticFindObject("/Script/Voxel.Default__VoxelDataTools")
    local plots,queue={},{}
    local serial,received,tick=0,0,0
    local plotRevision,nextScan=nil,1
    local previous,lastFrame
    local subscribers={}
    local radius=6
    local width=radius*2+1
    local function key(x,y,z) return x..","..y..","..z end
    local function sample(zone)
        local f=assert(io.open(folder.."/voxel.query","w"))
        f:write(zone.name," ",zone.x," ",zone.y," ",zone.z," ",radius)
        f:close()
        local path=folder.."/voxel.values"
        os.remove(path)
        reader()
        f=assert(io.open(path,"rb"),"Could not read voxel densities for "..zone.name)
        local raw=f:read("*a"); f:close()
        assert(#raw==width^3*4,"Incomplete voxel density sample")
        return raw
    end
    local function index(zone,x,y,z)
        local dx,dy,dz=x-zone.x+radius,y-zone.y+radius,z-zone.z+radius
        if math.min(dx,dy,dz)<0 or math.max(dx,dy,dz)>=width then return end
        return 1+4*(dx+width*(dy+width*dz))
    end
    local function enqueue(name,rows)
        if #rows==0 then return end
        serial=serial+1
        queue[#queue+1]={seq=serial,line=name.." "..table.concat(rows,";")}
    end
    local function observe(zone)
        local raw=sample(zone)
        if previous and previous.name==zone.name then
            local rows={}
            if previous.raw~=raw or next(previous.corrected) or zone.x~=previous.x or zone.y~=previous.y or zone.z~=previous.z then
                local x0=math.max(zone.x,previous.x)-radius
                local x1=math.min(zone.x,previous.x)+radius
                local dirty=next(previous.corrected)~=nil
                for z=math.max(zone.z,previous.z)-radius,math.min(zone.z,previous.z)+radius do
                    for y=math.max(zone.y,previous.y)-radius,math.min(zone.y,previous.y)+radius do
                        local bytes=(x1-x0+1)*4
                        if bytes>0 then
                            local a,b=index(previous,x0,y,z),index(zone,x0,y,z)
                            if dirty or previous.raw:sub(a,a+bytes-1)~=raw:sub(b,b+bytes-1) then
                                for x=x0,x1 do
                                    local before=previous.corrected[a] or string.unpack("<f",previous.raw,a)
                                    local after=string.unpack("<f",raw,b)
                                    if math.abs(before-after)>0.000001 then
                                        rows[#rows+1]=string.format("%s,%.8g,%.8g",key(x,y,z),before,after)
                                    end
                                    a,b=a+4,b+4
                                end
                            end
                        end
                    end
                end
            end
            enqueue(zone.name,rows)
            if #rows>0 then publish("terrain-last-local.txt",zone.name.." "..#rows.." changed samples") end
        end
        zone.raw,zone.corrected=raw,{}
        previous=zone
    end
    local function localZone(c,pawn)
        local tool,w=c.CarryingItem,c.VoxelWorld
        if not tool:IsValid() or not w:IsValid() or not w:IsCreated() then return end
        local class=tool:GetClass():GetFName():ToString()
        local shovel=class:find("Shovel",1,true)~=nil
        if not shovel and not class:find("Pickaxe",1,true) then return end
        local pos=pawn:K2_GetActorLocation()
        local p=c.CrosshairTraceHit.ImpactPoint
        if (pos.X-p.X)^2+(pos.Y-p.Y)^2+(pos.Z-p.Z)^2>500^2 then p={X=pos.X,Y=pos.Y,Z=pos.Z-80} end
        local q=w:K2_GlobalToLocal({X=p.X,Y=p.Y,Z=p.Z},0)
        return {name=w:GetFName():ToString(),x=q.X,y=q.Y,z=q.Z,loaded=shovel and tool.Dirt:IsVisible()}
    end
    -- Read an incoming cell block once to resolve concurrent edits against host data.
    local function apply(payload)
        local name,body=payload:match("^(BP_HydroVoxelWorld[%w_]*) (.+)$")
        local w=plots[name]
        if not w or not w:IsValid() or not w:IsCreated() then return false end
        local cells={}
        local minX,minY,minZ,maxX,maxY,maxZ
        for row in body:gmatch("[^;]+") do
            local x,y,z,old,new=row:match("^(%-?%d+),(%-?%d+),(%-?%d+),([%d%.eE%+%-]+),([%d%.eE%+%-]+)$")
            x,y,z,old,new=tonumber(x),tonumber(y),tonumber(z),tonumber(old),tonumber(new)
            if not old or not new or math.max(math.abs(old),math.abs(new))>1 or math.max(math.abs(x),math.abs(y),math.abs(z))>w.WorldSizeInVoxel or #cells>=width^3 then return false end
            minX,minY,minZ=math.min(minX or x,x),math.min(minY or y,y),math.min(minZ or z,z)
            maxX,maxY,maxZ=math.max(maxX or x,x),math.max(maxY or y,y),math.max(maxZ or z,z)
            cells[#cells+1]={x,y,z,old,new}
        end
        if #cells==0 or math.max(maxX-minX,maxY-minY,maxZ-minZ)>=width then return false end
        local box={name=name,x=(minX+maxX)//2,y=(minY+maxY)//2,z=(minZ+maxZ)//2}
        local raw=sample(box)
        local result={}
        for _,s in ipairs(cells) do
            local x,y,z=s[1],s[2],s[3]
            local current=string.unpack("<f",raw,index(box,x,y,z))
            local target=s[5]
            if seat=="A" and math.abs(current-s[4])>0.000001 then target=current end
            if math.abs(current-target)>0.000001 then data:SetValue(w,{X=x,Y=y,Z=z},target) end
            if previous and previous.name==name then
                local i=index(previous,x,y,z)
                if i then previous.corrected[i]=target end
            end
            if seat=="A" then result[#result+1]=string.format("%s,%.8g,%.8g",key(x,y,z),current,target) end
        end
        w["BeenEdited?"]=true
        enqueue(name,result)
        publish("terrain-last-peer.txt",name.." "..#cells.." authoritative samples")
        return true
    end
    return function(c,pawn)
        tick=tick+1
        local revision=_G.HydroActorRevision and _G.HydroActorRevision("BP_HydroVoxelWorld_C")
        if tick>=nextScan or revision~=plotRevision then
            nextScan=tick+(revision and 677 or 131)
            plotRevision=revision
            plots={}
            for _,w in ipairs(FindAllOf("BP_HydroVoxelWorld_C") or {}) do
                if w:IsValid() and w:GetFullName():find("PersistentLevel",1,true) then plots[w:GetFName():ToString()]=w end
            end
        end
        if tick%2==1 then
            local zone=localZone(c,pawn)
            if previous and (not zone or previous.name~=zone.name or math.max(math.abs(previous.x-zone.x),math.abs(previous.y-zone.y),math.abs(previous.z-zone.z))>1) then
                local w=plots[previous.name]
                if w and w:IsValid() and w:IsCreated() then observe({name=previous.name,x=previous.x,y=previous.y,z=previous.z}) end
            end
            if not zone then previous=nil
            elseif not previous or zone.name~=previous.name or zone.loaded~=previous.loaded
                or zone.x~=previous.x or zone.y~=previous.y or zone.z~=previous.z or tick%16==1 then observe(zone) end
        end
        local peers=seat=="A" and _G.HydroPeers
        if peers then
            -- Each late join starts from the same seed save. Replay its ordered
            -- voxel edits using an independent cursor for every guest.
            for id in pairs(subscribers) do if not peers.has(id) then subscribers[id]=nil end end
            for _,id in ipairs(peers.ids()) do
                local s=subscribers[id] or {ack=0,received=0}
                subscribers[id]=s
                local msg=peers.take(id,"world.in")
                if msg then
                    local ack,seq,body=msg:match("^%d+ (%d+) (%d+) ?(.*)$")
                    ack,seq=tonumber(ack),tonumber(seq)
                    if ack==s.ack+1 and ack<=serial then s.ack=ack end
                    if seq==s.received+1 and apply(body) then s.received=seq end
                end
                local first=queue[s.ack+1]
                local frame=s.received.." "..(first and (first.seq.." "..first.line) or "0")
                if frame~=s.last or tick%20==0 then peers.publish(id,"world.out",tick.." "..frame); s.last=frame end
            end
            return
        end
        local msg=take("world.in")
        if msg then
            local _,ack,seq,body=msg:match("^(%d+) (%d+) (%d+) ?(.*)$")
            ack,seq=tonumber(ack),tonumber(seq)
            if queue[1] and queue[1].seq==ack then table.remove(queue,1) end
            if seq==received+1 and apply(body) then received=seq end
        end
        local first=queue[1]
        local frame=received.." "..(first and (first.seq.." "..first.line) or "0")
        if frame~=lastFrame or tick%20==0 then publish("world.out",tick.." "..frame); lastFrame=frame end
    end
end
