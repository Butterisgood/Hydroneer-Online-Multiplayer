-- The host keeps the native NPC patrols. On the guest only CharacterMovement
-- yields authority; proximity overlaps, requests, dialogue and animation still tick.
local function valid(o) return o and o:IsValid() end
local function angle(a,b,t) return a+((b-a+180)%360-180)*t end
local delay=0.12
local function present(s,when)
    local a,b=s.previous,s.current
    if not a then return b.x,b.y,b.z,b.yaw end
    if s.before and when<a.time then a,b=s.before,a end
    local span=math.max(0.001,math.min(0.24,b.time-a.time))
    local t=math.max(0,math.min(1,1+(when-b.time)/span))
    local extra=math.max(0,math.min(0.12,when-b.time))
    return a.x+(b.x-a.x)*t+b.vx*extra,a.y+(b.y-a.y)*t+b.vy*extra,
        a.z+(b.z-a.z)*t+b.vz*extra,angle(a.yaw,b.yaw,t)
end
local function restore(s,poses)
    if poses then poses.release(s) end
    local n=s.npc
    if s.pathTicked and valid(s.path) then s.path:SetComponentTickEnabled(true) end
    if not valid(n) then return end
    local m=n.CharacterMovement
    if valid(m) then
        m.Velocity={X=0,Y=0,Z=0}
        n.RootComponent.ComponentVelocity={X=0,Y=0,Z=0}
        m.MovementMode=s.mode
        n.bUseControllerRotationYaw=s.face
        if s.ticked then m:SetComponentTickEnabled(true) end
    end
end
return function(seat,session,take,publish,aiClass,poses)
    local ordered,observed,replicas,moving,guarded={},{},{},{},{}
    local source,world,worldAddress,peerSession
    local round,seq,lastSeq,nextUpdate,lastSend,lastReceive=0,0,0,0,-10,-10
    local offset,lastRenderTime,eye
    local hostSide=seat=="A"

    local function release()
        for _,s in pairs(replicas) do restore(s,poses) end
        replicas,moving,guarded,observed,ordered={},{},{},{},{}
        source,peerSession,offset,lastRenderTime,eye=nil,nil,nil,nil,nil
        lastSeq,nextUpdate,lastSend,lastReceive=0,0,-10,-10
    end
    local function capture(n,now,old)
        local p,r,v=n:K2_GetActorLocation(),n:K2_GetActorRotation(),n:GetVelocity()
        local mode=n.CharacterMovement.MovementMode
        -- Dormant patrols can keep their last nonzero physics velocity with MOVE_None.
        local vx,vy,vz=0,0,0
        if mode~=0 then vx,vy,vz=v.X,v.Y,v.Z end
        local data=string.format("%.1f,%.1f,%.1f,%.1f,%.1f,%.1f,%.1f,%d",
            p.X,p.Y,p.Z,r.Yaw,vx,vy,vz,mode)
        if old and old.data==data then return old end
        return {address=n:GetAddress(),data=data,wire=string.format("%.3f,%s",now,data),
            active=vx*vx+vy*vy+vz*vz>1 or (old~=nil and old.data~=data)}
    end
    local function host(actors,now,dirty)
        round=round+1
        for i,id in ipairs(ordered) do
            local r,old=actors[id],observed[id]
            -- Resting characters rotate through three sampling groups. Walking
            -- characters continue at the full network cadence.
            if (not old or old.active or i%3==round%3) and valid(r.npc) then
                local state=capture(r.npc,now,old)
                if state~=old then observed[id]=state; dirty=true
                else state.active=false end
                if poses then
                    local token=old and old.pose
                    local nextPose=old and old.nextPose or 0
                    local lastSeen=old and old.poseSeen
                    if now>=nextPose then
                        token,lastSeen=poses.capture(r.npc,token,lastSeen,now)
                        nextPose=now+0.16+(i%5)*0.015
                        if old and old.pose~=token then dirty=true end
                    end
                    state.pose,state.nextPose,state.poseSeen=token,nextPose,lastSeen
                end
            end
        end
        if not dirty and now-lastSend<0.8 then return end
        seq=seq+1
        local rows,tokens={},{}
        for _,id in ipairs(ordered) do
            local state=observed[id]
            if state then
                rows[#rows+1]=id..","..state.wire
                tokens[#tokens+1]=state.pose
            end
        end
        -- Two symbols per NPC in exactly the transform row order. Older peers
        -- ignore this trailing section (it contains no commas).
        local suffix=poses and ";P1;"..table.concat(tokens) or ""
        publish("npc.out",string.format("N1|%s|%s|%d|%.3f|%s%s",session,world,seq,now,table.concat(rows,";"),suffix))
        lastSend=now
    end
    local function constrain(s)
        local n=s.npc
        local m=n.CharacterMovement
        if m:IsComponentTickEnabled() then s.ticked=true; m:SetComponentTickEnabled(false) end
        if n.bUseControllerRotationYaw then n.bUseControllerRotationYaw=false end
        local c=n.Controller
        if aiClass and valid(c) and c:IsA(aiClass) then
            local path=c.PathFollowingComponent
            if valid(path) then
                local address=path:GetAddress()
                if s.pathAddress~=address then
                    if s.pathTicked and valid(s.path) then s.path:SetComponentTickEnabled(true) end
                    s.path,s.pathAddress,s.pathTicked=path,address,false
                    c:StopMovement()
                end
                if path:IsComponentTickEnabled() then
                    s.pathTicked=true
                    path:SetComponentTickEnabled(false)
                end
            end
        end
    end
    local function bind(r)
        local n=r.npc
        local s={npc=n,address=r.address,mode=n.CharacterMovement.MovementMode,face=n.bUseControllerRotationYaw}
        constrain(s)
        return s
    end
    local function place(s,x,y,z,yaw)
        s.npc:K2_SetActorLocationAndRotation({X=x,Y=y,Z=z},{Pitch=0,Yaw=yaw,Roll=0},false,{},true)
    end
    local function drifted(s,x,y,z,yaw)
        local p=s.npc:K2_GetActorLocation()
        return (p.X-x)^2+(p.Y-y)^2+(p.Z-z)^2>1 or math.abs((s.npc:K2_GetActorRotation().Yaw-yaw+180)%360-180)>1
    end
    local function accept(id,r,row,now,pose)
        local s=replicas[id]
        local audit=s and now>=s.nextAudit
        if audit then
            s.nextAudit=now+0.45+(id:byte(-1)%7)*0.05
            constrain(s)
            if not moving[id] and not guarded[id] then
                local b=s.current
                if drifted(s,b.x,b.y,b.z,b.yaw) then guarded[id]=s end
            end
        end
        if s and s.row==row then
            if poses and (audit or s.pose~=pose) then poses.apply(s,pose or "xx"); s.pose=pose end
            return
        end
        local nums={}
        for token in row:gmatch("[^,]+") do
            local n=tonumber(token)
            if not n or n~=n or math.abs(n)>1e8 or #nums>=9 then return end
            nums[#nums+1]=n
        end
        if #nums~=9 or nums[9]<0 or nums[9]>6 or nums[9]%1~=0 then return end
        if not s then
            s=bind(r)
            s.nextAudit=now+0.45+(id:byte(-1)%7)*0.05
            replicas[id]=s
        end
        if poses and (audit or s.pose~=pose) then poses.apply(s,pose or "xx"); s.pose=pose end
        local b={time=nums[1],x=nums[2],y=nums[3],z=nums[4],yaw=nums[5],vx=nums[6],vy=nums[7],vz=nums[8]}
        local a=s.current
        -- Off-screen patrols still take every authoritative update. Only nearby
        -- or recently rendered characters need transforms between packets.
        s.sampleOnly=eye and (b.x-eye.X)^2+(b.y-eye.Y)^2+(b.z-eye.Z)^2>5000^2 and not s.npc:WasRecentlyRendered(0.3)
        -- A newly streamed character or a genuine teleport snaps once.
        if s.sampleOnly or not a or (b.x-a.x)^2+(b.y-a.y)^2+(b.z-a.z)^2>600^2 or b.time<a.time then
            place(s,b.x,b.y,b.z,b.yaw)
            a=nil
        end
        s.before,s.previous,s.current,s.row=a and s.previous or nil,a,b,row
        local velocity={X=b.vx,Y=b.vy,Z=b.vz}
        s.npc.CharacterMovement.Velocity=velocity
        s.npc.RootComponent.ComponentVelocity=velocity
        s.npc.CharacterMovement.MovementMode=nums[9]
        if a then moving[id]=s else moving[id]=nil end
    end
    local function guest(actors,now)
        local wire=take("npc.in")
        if wire and #wire<=150000 then
            local sender,map,id,stamp,body=wire:match("^N1|(%x+)|([%w_]+)|(%d+)|([%d.]+)|(.*)$")
            local serial,sent=tonumber(id),tonumber(stamp)
            if sender and #sender==32 and map==world and sent and (peerSession~=sender or serial>lastSeq) then
                if peerSession and peerSession~=sender then
                    for _,s in pairs(replicas) do restore(s,poses) end
                    replicas,moving,guarded,offset={},{},{},nil
                end
                local diff=now-sent
                offset=offset and math.min(diff,offset+0.001) or diff
                peerSession,lastSeq,lastReceive=sender,serial,now
                local presentIds={}
                local numeric,tokens=body:match("^(.-);P1;([0-9a-ex]*)$")
                body=numeric or body
                local cursor=1
                for key,row in body:gmatch("([%w_%-]+),([^;]+)") do
                    local r=actors[key]
                    if r and valid(r.npc) then
                        accept(key,r,row,now,tokens and tokens:sub(cursor,cursor+1))
                        presentIds[key]=true
                    end
                    cursor=cursor+2
                end
                for key,s in pairs(replicas) do
                    if not presentIds[key] then restore(s,poses); replicas[key],moving[key],guarded[key]=nil,nil,nil end
                end
            end
        end
        if peerSession and now-lastReceive>3 then release() end
    end
    local function tick(pc,actors,map,now)
        local address=pc:GetWorld():GetAddress()
        if worldAddress~=address then
            release()
            world,worldAddress=map,address
        end
        if now<nextUpdate then return end
        nextUpdate=now+0.10
        local changed=source~=actors
        if changed then
            source,ordered=actors,{}
            for id in pairs(actors) do ordered[#ordered+1]=id end
            table.sort(ordered)
            for id,s in pairs(observed) do
                if not actors[id] or actors[id].address~=s.address then observed[id]=nil end
            end
            for id,s in pairs(replicas) do
                if not actors[id] or actors[id].address~=s.address then restore(s,poses);replicas[id],moving[id],guarded[id]=nil,nil,nil end
            end
        end
        if hostSide then host(actors,now,changed)
        else
            local pawn=pc.Pawn
            if valid(pawn) then eye=pawn:K2_GetActorLocation() end
            guest(actors,now)
        end
    end
    local function render(now)
        if not offset then return end
        lastRenderTime=now-offset-delay
        for id,s in pairs(moving) do
            if valid(s.npc) then
                local x,y,z,yaw=present(s,lastRenderTime)
                place(s,x,y,z,yaw)
                if lastRenderTime>=s.current.time+0.12 then moving[id]=nil end
            else moving[id]=nil end
        end
        -- Some blueprint patrol/optimization tasks can move a capsule directly.
        -- Guard only characters observed diverging, even when the host is stationary.
        for id,s in pairs(guarded) do
            if not valid(s.npc) then guarded[id]=nil
            elseif not moving[id] then
                local x,y,z,yaw=present(s,lastRenderTime)
                if drifted(s,x,y,z,yaw) then place(s,x,y,z,yaw) end
            end
        end
    end
    local function probe(now)
        local rows={string.format("seq=%d presentation=%.3f now=%.3f",hostSide and seq or lastSeq,lastRenderTime or -1,now or -1)}
        for _,id in ipairs(ordered) do
            local r=source[id]
            if valid(r.npc) then
                local p=r.npc:K2_GetActorLocation()
                local s=replicas[id]
                local sample=hostSide and observed[id] and observed[id].wire or s and s.row
                local x,y,z
                if s and s.current and lastRenderTime then x,y,z=present(s,lastRenderTime) end
                local mode=hostSide and "host" or (s and s.previous and "render" or "snapshot")
                rows[#rows+1]=string.format("%s at %.1f %.1f %.1f sample %s expected %s mode %s",id,p.X,p.Y,p.Z,
                    sample or "-",x and string.format("%.1f %.1f %.1f",x,y,z) or "-",mode)
            end
        end
        return table.concat(rows,"\n")
    end
    return {tick=tick,render=render,release=release,probe=probe}
end
