-- Multiplex the existing per-chassis state machines over the fleet channel.
-- Actor addresses stay local. The host assigns IDs and includes each vehicle's
-- original transform so guests can bind to the copy loaded from the same save.
return function(seat,take,publish,playing,make,catalog,starter)
    local host=seat=="A"
    local peers=host and _G.HydroPeers
    local game=StaticFindObject("/Script/Engine.Default__GameplayStatics")
    local fleet,byAddress,received={},{},{}
    local nextId,serial,nextScan,nextSpawn=0,0,0,0
    local alive=catalog.alive

    local function unpackFrame(wire)
        if not wire then return end
        local seq,body=wire:match("^F1 (%d+) ?(.*)$")
        if seq and #seq<15 then return tonumber(seq),body end
    end
    local function remember(sender,wire)
        local seq,body=unpackFrame(wire)
        if not seq or seq<=(received[sender] or 0) then return end
        received[sender]=seq
        return body
    end
    local function add(id,class,origin,paint,now)
        local rec={id=id,class=class,origin=origin,paint=paint,first=now,
            input={},lastInput={},output={},nextTick=0}
        local function read(key)
            local value=rec.input[key]
            rec.input[key]=nil
            return value
        end
        local function send(key,value) rec.output[key]=value end
        local scoped=peers and {ids=peers.ids,has=peers.has,
            take=function(key) return read(key) end,publish=function(key,_,value) send(key,value) end}
        rec.sync=make(seat,function() return read("single") end,function(_,value) send("single",value) end,
            playing,{actor=function() return rec.actor end,peers=scoped})
        fleet[id]=rec
        return rec
    end
    local function bind(rec,actor)
        rec.actor,rec.address=actor,actor:GetAddress()
        byAddress[rec.address]=rec
    end
    local function remove(id,rec)
        rec.sync.release()
        if rec.address and byAddress[rec.address]==rec then byAddress[rec.address]=nil end
        if rec.spawned and alive(rec.actor) then rec.actor:K2_DestroyActor() end
        fleet[id]=nil
    end
    local function scan(c)
        local world=c:GetWorld():GetAddress()
        local legacy=starter()
        local legacyAddress=alive(legacy) and legacy:GetAddress()
        local result={}
        for _,a in ipairs(FindAllOf("BP_ParentVehicle_C") or {}) do
            if alive(a) and a:GetWorld():GetAddress()==world then
                local class=a:GetClass():GetFName():ToString()
                if catalog.variants[class] and a:GetAddress()~=legacyAddress and not byAddress[a:GetAddress()] then
                    result[#result+1]={actor=a,class=class,origin=catalog.pose(a)}
                end
            end
        end
        return result
    end
    local function discover(c,now)
        for _,entry in ipairs(scan(c)) do
            local actor,class=entry.actor,entry.class
            nextId=nextId+1
            bind(add(tostring(nextId),class,entry.origin,class=="BP_HydroTruck_MK2_C" and actor.Paint or 0,now),actor)
        end
    end
    local function input(rec,sender,value)
        if value~="-" and rec.lastInput[sender]~=value then
            rec.lastInput[sender],rec.input[sender]=value,value
        end
    end
    local function fromGuest(sender,wire)
        local body=remember(sender,wire)
        if not body then return end
        for row in body:gmatch("[^\t]+") do
            local id,value=row:match("^(%d+) (.+)$")
            local rec=fleet[id]
            if rec then input(rec,sender,value) end
        end
    end
    local function authority(now,wire)
        local body=remember("host",wire)
        if not body then return end
        local present={}
        for row in body:gmatch("[^\t]+") do
            local id,class,paint,coords,value=row:match("^(%d+) ([%w_]+) (%d+) ([^|]+)|(.+)$")
            if id and #id<=9 and catalog.variants[class] then
                local rec=fleet[id]
                if not rec then
                    local origin={}
                    for word in coords:gmatch("%S+") do
                        local n=tonumber(word)
                        if not n or n~=n or math.abs(n)>10000000 then origin={}; break end
                        origin[#origin+1]=n
                    end
                    if #origin==6 and tonumber(paint)<=16 then rec=add(id,class,origin,tonumber(paint),now) end
                end
                if rec and rec.class==class then
                    present[id]=true
                    input(rec,"single",value)
                end
            end
        end
        for id,rec in pairs(fleet) do if not present[id] then remove(id,rec) end end
    end
    local function matchVehicles(c,now)
        local available=scan(c)
        local pending={}
        for _,rec in pairs(fleet) do if not rec.actor then pending[#pending+1]=rec end end
        table.sort(pending,function(a,b) return tonumber(a.id)<tonumber(b.id) end)
        for _,rec in ipairs(pending) do
            local best,distance
            for i,entry in ipairs(available) do
                if entry.class==rec.class then
                    local p,q=entry.origin,rec.origin
                    local d=(p[1]-q[1])^2+(p[2]-q[2])^2+(p[3]-q[3])^2
                    if d<900^2 and (not distance or d<distance) then best,distance=i,d end
                end
            end
            if best then bind(rec,table.remove(available,best).actor)
            elseif now-rec.first>0.8 and now>=nextSpawn then
                nextSpawn=now+0.5
                local actor=catalog.spawn(c,rec.class,rec.origin,rec.paint)
                if alive(actor) then rec.spawned=true; bind(rec,actor) end
            end
        end
    end
    local function send(sender)
        local rows={}
        for id,rec in pairs(fleet) do
            local state=rec.output[sender] or "-"
            if host then
                if not rec.metadata then
                    rec.metadata=id.." "..rec.class.." "..rec.paint.." "..table.concat(rec.origin," ").."|"
                end
                rows[#rows+1]=rec.metadata..state
            elseif rec.actor then rows[#rows+1]=id.." "..state end
        end
        local wire="F1 "..serial.." "..table.concat(rows,"\t")
        if peers then peers.publish(sender,"vehicles.out",wire) else publish("vehicles.out",wire) end
    end
    local function update(rec,operation,...)
        local ok,err=xpcall(rec.sync[operation],function(e) return debug.traceback(tostring(e),2) end,...)
        if not ok then
            local message=rec.class.." "..operation..": "..tostring(err)
            if rec.lastError~=message then
                rec.lastError=message
                publish("vehicles-error.txt",message)
            end
        end
        return ok
    end
    local function tick(c,char)
        local now=game:GetRealTimeSeconds(c)
        local riding=c.Pawn
        local address=riding:IsValid() and riding:GetAddress()
        local needMatch=false
        for id,rec in pairs(fleet) do
            if rec.actor and not alive(rec.actor) then
                if host then remove(id,rec)
                else
                    byAddress[rec.address]=nil
                    rec.actor,rec.address=nil,nil
                end
            end
            if not rec.actor then needMatch=true end
        end
        if host then
            if now>=nextScan or (address and not byAddress[address] and catalog.variants[riding:GetClass():GetFName():ToString()]) then
                nextScan=now+0.8
                discover(c,now)
            end
            if peers then
                for _,id in ipairs(peers.ids()) do fromGuest(id,peers.take(id,"vehicles.in")) end
            else fromGuest("single",take("vehicles.in")) end
        else
            local wire=take("vehicles.in")
            if wire then authority(now,wire) end
            if now>=nextScan and (needMatch or wire) then
                for _,rec in pairs(fleet) do if not rec.actor then needMatch=true; break end end
                if needMatch then nextScan=now+0.5; matchVehicles(c,now) end
            end
        end
        local changed=false
        for _,rec in pairs(fleet) do
            if rec.actor and (now>=rec.nextTick or rec.sync.occupied() or rec.address==address or next(rec.input)) then
                changed=update(rec,"tick",c,char) or changed
                rec.nextTick=now+0.65
            end
        end
        serial=serial+1
        if changed or serial%15==1 then
            if peers then for _,id in ipairs(peers.ids()) do send(id) end else send("single") end
        end
    end
    local function riding(id)
        for _,rec in pairs(fleet) do if rec.sync.riding(id) then return true end end
        return false
    end
    return {
        tick=tick,riding=riding,
        render=function() for _,rec in pairs(fleet) do update(rec,"render") end end,
        present=function(primary,party) for _,rec in pairs(fleet) do update(rec,"present",primary,party) end end,
        forget=function(actor) for _,rec in pairs(fleet) do rec.sync.forget(actor) end end,
        release=function() for id,rec in pairs(fleet) do remove(id,rec) end; received={} end,
    }
end
