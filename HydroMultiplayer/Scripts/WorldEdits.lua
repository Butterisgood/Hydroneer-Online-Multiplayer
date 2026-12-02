-- Capture terrain edits on the game thread. The host orders guest proposals
-- and returns authoritative densities, including conflicts.
return function(seat,take,publish)
    local folder=os.getenv("HYDRONEER_DIAGNOSTICS_DIR")
    local reader=assert(package.loadlib(os.getenv("HYDRONEER_MOD_SCRIPTS").."/VoxelPatchBatch.dll","sample_plot"))
    _G.HydroTerrainReader={get=function() return reader end,set=function(fn) reader=fn end}
    local data=StaticFindObject("/Script/Voxel.Default__VoxelDataTools")
    local plots,queue={},{}
    local serial,received,tick=0,0,0
    local plotRevision,nextScan=nil,1
    local previous,previousVehicle,lastFrame
    local subscribers={}
    local vehicleEdits={}
    local landscapeVehicles={
        BP_HydroMole_C={part="DrillDigPivot", active="UsingDrill", front=110, reach=620, height=500},
        BP_HydroRoller_C={part="RollerDigRef2", active="RollerState", front=-40, reach=650, height=300},
        BP_HydroThaw_C={part="DigLocation", active="IsDigging", front=0, reach=600, height=500},
    }
    local radius=6
    local width=radius*2+1
    local function key(x,y,z) return x..","..y..","..z end
    local function sample(zone)
        local f=assert(io.open(folder.."/voxel.query","w"))
        local rx,ry,rz=zone.rx or radius,zone.ry or radius,zone.rz or radius
        f:write(zone.name," ",zone.x," ",zone.y," ",zone.z," ",rx," ",ry," ",rz)
        f:close()
        local path=folder.."/voxel.values"
        os.remove(path)
        reader()
        f=assert(io.open(path,"rb"),"Could not read voxel densities for "..zone.name)
        local raw=f:read("*a"); f:close()
        assert(#raw==(rx*2+1)*(ry*2+1)*(rz*2+1)*4,"Incomplete voxel density sample")
        return raw
    end
    local function index(zone,x,y,z)
        local rx,ry,rz=zone.rx or radius,zone.ry or radius,zone.rz or radius
        local dx,dy,dz=x-zone.x+rx,y-zone.y+ry,z-zone.z+rz
        if dx<0 or dy<0 or dz<0 or dx>rx*2 or dy>ry*2 or dz>rz*2 then return end
        return 1+4*(dx+(rx*2+1)*(dy+(ry*2+1)*dz))
    end
    local function enqueue(name,rows)
        if #rows==0 then return end
        serial=serial+1
        queue[#queue+1]={seq=serial,line=name.." "..table.concat(rows,";")}
    end
    local function addVehicleCell(zone,x,y,z,before,after)
        local name=zone.name
        local change=vehicleEdits[name]
        if not change then
            change={tiles={},order={},vehicle=zone.class}
            vehicleEdits[name]=change
        end
        local tileKey=key(x//width,y//width,z//width)
        local tile=change.tiles[tileKey]
        if not tile then
            tile={byCell={},cells={}}
            change.tiles[tileKey]=tile
            change.order[#change.order+1]=tile
        end
        local cellKey=key(x,y,z)
        local cell=tile.byCell[cellKey]
        if cell then
            cell.new=after
        else
            cell={key=cellKey,old=before,new=after}
            tile.byCell[cellKey]=cell
            tile.cells[#tile.cells+1]=cell
        end
    end
    local function flushVehicleEdits()
        for name,change in pairs(vehicleEdits) do
            local count=0
            for _,tile in ipairs(change.order) do
                local rows={}
                for _,cell in ipairs(tile.cells) do
                    if math.abs(cell.old-cell.new)>0.000001 then
                        rows[#rows+1]=string.format("%s,%.8g,%.8g",cell.key,cell.old,cell.new)
                        count=count+1
                        if #rows==512 then enqueue(name,rows); rows={} end
                    end
                end
                enqueue(name,rows)
            end
            if count>0 then publish("terrain-last-vehicle.txt",change.vehicle.." "..name.." "..count.." changed samples") end
        end
        vehicleEdits={}
    end
    local function observe(zone,prior)
        local raw=sample(zone)
        if prior and prior.name==zone.name then
            local rows={}
            if prior.raw~=raw or next(prior.corrected) or zone.x~=prior.x or zone.y~=prior.y or zone.z~=prior.z then
                local rx,ry,rz=zone.rx or radius,zone.ry or radius,zone.rz or radius
                local x0=math.max(zone.x,prior.x)-rx
                local x1=math.min(zone.x,prior.x)+rx
                local rowBytes=(rx*2+1)*4
                for z=math.max(zone.z,prior.z)-rz,math.min(zone.z,prior.z)+rz do
                    for y=math.max(zone.y,prior.y)-ry,math.min(zone.y,prior.y)+ry do
                        local bytes=(x1-x0+1)*4
                        if bytes>0 then
                            local a,b=index(prior,x0,y,z),index(zone,x0,y,z)
                            if prior.correctedRows[(a-1)//rowBytes] or prior.raw:sub(a,a+bytes-1)~=raw:sub(b,b+bytes-1) then
                                for x=x0,x1 do
                                    local before=prior.corrected[a] or string.unpack("<f",prior.raw,a)
                                    local after=string.unpack("<f",raw,b)
                                    if math.abs(before-after)>0.000001 then
                                        if zone.class then
                                            if math.max(math.abs(x),math.abs(y),math.abs(z))<=zone.limit then
                                                addVehicleCell(zone,x,y,z,before,after)
                                            end
                                        else rows[#rows+1]=string.format("%s,%.8g,%.8g",key(x,y,z),before,after) end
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
        zone.raw,zone.corrected,zone.correctedRows=raw,{},{}
        return zone
    end
    local function vehicleZone(c)
        local actor=c.Pawn
        if not actor:IsValid() then return end
        local class=actor:GetClass():GetFName():ToString()
        local def=landscapeVehicles[class]
        if not def then return end
        local part=actor[def.part]
        if not part:IsValid() then return end
        local pos,forward=part:K2_GetComponentLocation(),actor:GetActorForwardVector()
        local p={X=pos.X+forward.X*def.front,Y=pos.Y+forward.Y*def.front,Z=pos.Z}
        local plot,name,nearest
        for id,w in pairs(plots) do
            if w:IsValid() and w:IsCreated() then
                local o=w:K2_GetActorLocation()
                local distance=(o.X-p.X)^2+(o.Y-p.Y)^2
                if not nearest or distance<nearest then name,plot,nearest=id,w,distance end
            end
        end
        if not plot then return end
        local q=plot:K2_GlobalToLocal(p,0)
        local limit=plot.WorldSizeInVoxel
        if math.max(math.abs(q.X),math.abs(q.Y),math.abs(q.Z))>limit then return end
        local size=plot.VoxelSize
        local rx=math.min(34,math.ceil(def.reach/size))
        local rz=math.min(34,math.ceil(def.height/size))
        local active=actor[def.active]
        return {name=name,x=q.X,y=q.Y,z=q.Z,rx=rx,ry=rx,rz=rz,limit=limit,class=class,actor=actor:GetAddress(),
            active=active==true or type(active)=="number" and active>0}
    end
    local function watchVehicle(c)
        local zone=vehicleZone(c)
        local prior=previousVehicle
        if prior and (not zone or zone.actor~=prior.actor or zone.name~=prior.name) then
            local w=plots[prior.name]
            if w and w:IsValid() and w:IsCreated() then observe(prior,prior) end
            prior=nil
        end
        if not zone then previousVehicle=nil; return end
        local rate=zone.active and 8 or 18
        if not prior or zone.active~=prior.active or tick%rate==1 then
            previousVehicle=observe(zone,prior)
        end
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
    local function acceptCorrection(zone,name,x,y,z,target)
        if not zone or zone.name~=name then return end
        local i=index(zone,x,y,z)
        if i then
            zone.corrected[i]=target
            zone.correctedRows[(i-1)//(((zone.rx or radius)*2+1)*4)]=true
        end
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
            acceptCorrection(previous,name,x,y,z,target)
            acceptCorrection(previousVehicle,name,x,y,z,target)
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
        watchVehicle(c)
        -- Keep collecting the guest's overlapping passes while its earlier
        -- patch is in flight. The next batch sends each cell only once.
        if next(vehicleEdits) and (seat=="A" or #queue==0) then flushVehicleEdits() end
        if tick%2==1 then
            local zone=not previousVehicle and localZone(c,pawn)
            if previous and (not zone or previous.name~=zone.name or math.max(math.abs(previous.x-zone.x),math.abs(previous.y-zone.y),math.abs(previous.z-zone.z))>1) then
                local w=plots[previous.name]
                if w and w:IsValid() and w:IsCreated() then previous=observe({name=previous.name,x=previous.x,y=previous.y,z=previous.z},previous) end
            end
            if not zone then previous=nil
            elseif not previous or zone.name~=previous.name or zone.loaded~=previous.loaded
                or zone.x~=previous.x or zone.y~=previous.y or zone.z~=previous.z or tick%16==1 then previous=observe(zone,previous) end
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
