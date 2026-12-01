-- Host belt timers move cargo with AddActorWorldOffset. Rigid-body velocity
-- can stay zero, so sample the actual transforms on the host's timeline.
return function(place)
    local active={}
    local count,serial,frame=0,0,0
    local function forget(rec)
        if active[rec] then active[rec]=nil; count=count-1 end
    end
    local offset,lastStamp,viewer,forward
    local updates,moves,between,predicted,resets=0,0,0,0,0
    local latency,predictLimit=0.095,0.060
    local probe,probeLeft,observed,comparisons=nil,0,0,0
    local priorPosition,priorStamp
    local function clock(stamp,now)
        if lastStamp and stamp<lastStamp then active={}; count=0; offset=nil end
        local observed=now-stamp
        offset=offset and math.min(observed,offset+0.001) or observed
        lastStamp=stamp
    end
    local function same(a,b)
        if not a then return false end
        for i=1,6 do if a[i]~=b[i] then return false end end
        return true
    end
    local function push(rec,pose,stamp)
        if same(rec.restingCargoPose,pose) then
            rec.restingCargoTime=stamp
            return
        end
        local track=active[rec]
        local prev=track and track.samples[#track.samples]
        if prev and stamp<=prev.time then return end
        if prev and (stamp-prev.time>2 or (prev.pose[1]-pose[1])^2+
            (prev.pose[2]-pose[2])^2+(prev.pose[3]-pose[3])^2>200^2) then
            track=nil
            resets=resets+1
        end
        if not track then
            if not active[rec] then count=count+1 end
            serial=serial+1
            track={samples={},display=pose,phase=serial}
            active[rec]=track
            local rest=rec.restingCargoPose
            if rest and (rest[1]-pose[1])^2+(rest[2]-pose[2])^2+(rest[3]-pose[3])^2<=200^2 then
                track.samples[1]={pose=rest,time=math.max(rec.restingCargoTime,stamp-0.055)}
                track.display=rest
            else
                place(rec,pose)
            end
            rec.restingCargoPose,rec.restingCargoTime=nil,nil
        end
        local samples=track.samples
        local previous=samples[#samples]
        if previous then
            local gap=stamp-previous.time
            if gap>0 then
                track.interval=track.interval and track.interval*0.7+gap*0.3 or gap
            end
        end
        if not previous or not same(previous.pose,pose) then track.lastChange=stamp end
        samples[#samples+1]={time=stamp,pose=pose}
        if #samples>10 then table.remove(samples,1) end
        track.fresh=true
        updates=updates+1
    end
    local function poseAt(rows,t)
        while #rows>2 and t>=rows[2].time do table.remove(rows,1) end
        local a,b=rows[1],rows[2]
        if not b or t<=a.time then return a.pose,false end
        local span=b.time-a.time
        local extra=math.max(0,t-b.time)
        -- If updates stall, return to the last host pose once the short
        -- prediction window expires. Never run an item down an unseen belt.
        if extra>=0.15 then return b.pose,false end
        local duration=math.min(extra,predictLimit)
        if extra>predictLimit then duration=duration*(0.15-extra)/(0.15-predictLimit) end
        if duration>0 then
            local distance=math.sqrt((b.pose[1]-a.pose[1])^2+(b.pose[2]-a.pose[2])^2+(b.pose[3]-a.pose[3])^2)
            if distance>0 then duration=math.min(duration,25*span/distance) end
        end
        local u=extra>0 and 1+duration/span or (t-a.time)/span
        local p={}
        for i=1,3 do p[i]=a.pose[i]+(b.pose[i]-a.pose[i])*u end
        for i=4,6 do p[i]=a.pose[i]+((b.pose[i]-a.pose[i]+180)%360-180)*math.min(1,u) end
        return p,extra>0
    end
    local function render(now)
        if not offset then return end
        local hostNow=now-offset
        frame=frame+1
        -- Only an operator request enables this short check. Read the actual
        -- scene transform on successive frames carrying the same host sample.
        if probeLeft>0 then
            if not probe or not active[probe] then
                probe=next(active)
                priorPosition=nil
            end
            if probe and probe.reference then
                local a=probe.actor
                if a:IsValid() then
                    local p=a:K2_GetActorLocation()
                    local samples=active[probe].samples
                    local stamp=samples[#samples].time
                    if priorPosition and priorStamp==stamp then
                        comparisons=comparisons+1
                        if (p.X-priorPosition[1])^2+(p.Y-priorPosition[2])^2+(p.Z-priorPosition[3])^2>0.01 then
                            observed=observed+1
                        end
                    end
                    priorPosition,priorStamp={p.X,p.Y,p.Z},stamp
                end
            end
            probeLeft=probeLeft-1
            if probeLeft==0 then probe,priorPosition=nil,nil end
        end
        for rec,track in pairs(active) do
            local lanes=1
            if viewer and count>64 then
                local p=track.display
                local x,y,z=p[1]-viewer[1],p[2]-viewer[2],p[3]-viewer[3]
                local d=x*x+y*y+z*z
                lanes=d<350^2 and 1 or (d<650^2 and 2 or (d<1000^2 and 4 or 8))
                if forward and d>175^2 then
                    local dot=x*forward[1]+y*forward[2]+z*forward[3]
                    if dot<0 or dot*dot<d*0.16 then lanes=math.max(lanes,12) end
                end
            end
            if track.phase%lanes==frame%lanes then
                local t=math.max(track.renderTime or -math.huge,hostNow-math.max(latency,math.min(1.25,(track.interval or 0)*1.25)))
                track.renderTime=t
                -- Networked items leave this list on pickup, storage, and destruction.
                -- Only touch the engine object when its displayed transform changes.
                local a=not rec.reference and rec.actor
                if a and (not a:IsValid() or a:IsActorBeingDestroyed() or a.BeingCarriedBy:IsValid() or a.BeingStoredBy:IsValid()) then
                    forget(rec)
                else
                    local p,forward=poseAt(track.samples,t)
                    local previous=track.display
                    for i=1,6 do
                        if math.abs(p[i]-previous[i])>0.005 then
                            if not rec.reference or rec.actor:IsValid() then place(rec,p) else forget(rec); break end
                            track.display=p
                            moves=moves+1
                            if not track.fresh then between=between+1 end
                            if forward then predicted=predicted+1 end
                            break
                        end
                    end
                    track.fresh=false
                    local rows=track.samples
                    local newest=rows[#rows]
                    if t>=track.lastChange and #rows>=2 and same(rows[#rows-1].pose,newest.pose) then
                        rec.restingCargoPose,rec.restingCargoTime=newest.pose,newest.time
                        forget(rec)
                    end
                end
            end
        end
    end
    local function stats()
        local count=0
        for _ in pairs(active) do count=count+1 end
        probeLeft=120
        return string.format("active=%d samples=%d moves=%d betweenSnapshots=%d predicted=%d resets=%d observedSteps=%d/%d",
            count,updates,moves,between,predicted,resets,observed,comparisons)
    end
    return {clock=clock,push=push,render=render,stats=stats,viewer=function(p,f) viewer,forward=p,f end,
        remove=function(rec)
            if rec then forget(rec); rec.restingCargoPose,rec.restingCargoTime=nil,nil end
        end,clear=function()
            active={}; count=0; offset=nil; lastStamp=nil
        end}
end
