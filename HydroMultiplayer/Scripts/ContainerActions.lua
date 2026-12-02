-- A grounded container can change while the guest is holding a different tool.
-- Compare the guest's native result with the last applied state, then let the
-- host commit the interaction and roll any mineral rewards exactly once.
return function(seat,take,publish,contents,tracked)
    local api={ack=0}
    local queue,serial,watch={},0,{}
    local function valid(item) return item and item:IsValid() end
    local function values(token)
        if type(token)~="string" then return end
        local l,d,i,q,v=token:match("^C([012]),(%d+),(%d+),(%-?%d+),(%d+),[01],[01]$")
        if not l then return end
        return {liquid=tonumber(l),dirt=tonumber(d),ice=tonumber(i),quality=tonumber(q),vein=tonumber(v)}
    end
    local function classify(tool,cls,a,b)
        if not a or not b or not tool then return end
        if cls=="BP_Pan_C" and tool=="BP_Brush_C" and a.liquid>0 and a.dirt+a.ice>0 and (b.dirt+b.ice<a.dirt+a.ice or b.liquid==0) then return "scrub" end
        if tool:find("Shovel") or tool=="BP_Bucket_C" then
            if b.dirt>a.dirt and b.dirt-a.dirt<=16 then return "soil" end
            if b.ice>a.ice and b.ice-a.ice<=16 then return "ice" end
            if tool=="BP_Bucket_C" and a.liquid==0 and b.liquid>0 then return "pour" end
        end
    end
    local function enqueue(id,body)
        if #queue>=64 then return end
        serial=serial+1
        queue[#queue+1]={seq=serial,id=id,line=serial.." "..body}
        publish("action.out",queue[1].line)
    end
    function api.craft(id,toolId,kind)
        enqueue(id,table.concat({id,toolId,"craft",kind}," "))
    end
    function api.station(verb,key)
        enqueue(0,"station "..verb.." "..key)
    end
    function api.observe(held,tick)
        local tool=tracked[held]
        for id,r in pairs(tracked) do
            if (r.class=="BP_Pan_C" or r.class=="BP_Bucket_C") and valid(r.actor) then
                local now=contents.read(r.actor,r.class)
                if id~=held and r.owner=="-" and r.observed and r.observed~=now and tool then
                    local kind=classify(tool.class,r.class,values(r.observed),values(now))
                    if kind then
                        serial=serial+1
                        queue[#queue+1]={seq=serial,id=id,line=table.concat({serial,id,held,kind,r.observed,now}," ")}
                        if kind=="scrub" then watch[id]=tick+40 end
                    end
                end
                r.observed=now
            end
        end
        if queue[1] then publish("action.out",queue[1].line) end
    end
    function api.accept(ack)
        while queue[1] and queue[1].seq<=ack do table.remove(queue,1) end
    end
    function api.pending(id)
        for _,op in ipairs(queue) do if op.id==id then return true end end
        return false
    end
    function api.predictedResource(actor,tick,firstSeen)
        for id,untilTick in pairs(watch) do
            local r=tracked[id]
            if tick>untilTick or not r or not valid(r.actor) then watch[id]=nil
            elseif firstSeen>=untilTick-42 then
                local a,b=actor:K2_GetActorLocation(),r.actor:K2_GetActorLocation()
                if (a.X-b.X)^2+(a.Y-b.Y)^2+(a.Z-b.Z)^2<160^2 then return true end
            end
        end
        return false
    end
    local waiting,waitStart
    function api.host(held,tick,perform,owner)
        owner=owner or "B"
        local incoming=take("action.in")
        local line=waiting or incoming
        if not line then return end
        local seq,id,toolId,verb=line:match("^(%d+) (%d+) (%d+) craft ([a-z_]+)$")
        local station
        if not verb then seq,verb,station=line:match("^(%d+) station ([a-z_]+) ([%w_]+)$") end
        if verb then
            seq,id,toolId=tonumber(seq),tonumber(id) or 0,tonumber(toolId) or 0
            if seq~=api.ack+1 then return end
            -- A Blueprint may already have consumed its input when it raises
            -- an error. Settle that request once even in that case.
            local ok,status=xpcall(perform,function(err) return debug.traceback(tostring(err),2) end,verb,id,toolId,station)
            if not ok then
                publish("craft-error.txt",verb.." "..tostring(status))
                status="error"
            end
            -- The carry update and action travel on separate streams. Allow the
            -- matching pickup/pose to arrive before settling the interaction.
            if (status=="wait" or status=="out_of_reach") and (not waitStart or tick-waitStart<12) then
                waiting,waitStart=line,waitStart or tick
                return
            end
            waiting,waitStart=nil,nil
            if status=="wait" then status="carry_or_pose_expired" end
            api.ack=seq
            publish("craft-last.txt",table.concat({seq,verb,id,toolId,status}," "))
            return
        end
        local seq,id,toolId,kind,old,new=line:match("^(%d+) (%d+) (%d+) (%a+) (%S+) (%S+)$")
        seq,id,toolId=tonumber(seq),tonumber(id),tonumber(toolId)
        if seq~=api.ack+1 then return end
        local target,tool=tracked[id],tracked[toolId]
        api.ack=seq
        local before,after=values(old),values(new)
        if not target or not tool or held==id or held==toolId or target.owner~="-" or not valid(target.actor) or not valid(tool.actor)
            or (tool.owner~=owner and (tool.owner~="-" or (tool.lastGuestOwner or "B")~=owner or not tool.lastGuestTick or tick-tool.lastGuestTick>20))
            or (target.class~="BP_Pan_C" and target.class~="BP_Bucket_C")
            or classify(tool.class,target.class,before,after)~=kind then return end
        local a,b=target.actor:K2_GetActorLocation(),tool.actor:K2_GetActorLocation()
        if (a.X-b.X)^2+(a.Y-b.Y)^2+(a.Z-b.Z)^2>650^2 then return end
        local actual=values(contents.read(target.actor,target.class))
        if actual.dirt~=before.dirt or actual.ice~=before.ice or actual.liquid~=before.liquid then return end
        if kind=="scrub" then target.actor:Scrubbed()
        elseif kind=="pour" then target.actor:InLiquid(true,target.actor.RootComponent,after.liquid)
        else
            local n=kind=="soil" and after.dirt-before.dirt or after.ice-before.ice
            local previous=before.ice+before.dirt
            local quality=math.floor((after.quality*(previous+n)-actual.quality*previous)/n+0.5)
            if math.abs(quality)>100000 or after.vein>255 then return end
            if kind=="soil" then target.actor:AddDirt(quality,n,after.vein)
            else target.actor:AddIce(quality,n,after.vein) end
            if tool.class=="BP_Bucket_C" and before.liquid==0 and after.liquid>0 then
                target.actor:InLiquid(true,target.actor.RootComponent,after.liquid)
            end
        end
        publish("container-last.txt",seq.." "..kind.." "..target.class.." "..contents.read(target.actor,target.class))
    end
    return api
end
