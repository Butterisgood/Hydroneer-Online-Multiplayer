-- Present timestamped remote poses on the game thread between network updates.
return function()
    local samples, actor, world = {}, nil, nil
    local clock = StaticFindObject("/Script/Engine.Default__GameplayStatics")
    local function place(a, b, t)
        local yawDelta = (b.yaw - a.yaw + 180) % 360 - 180
        actor:K2_SetActorLocationAndRotation({
            X=a.x+(b.x-a.x)*t, Y=a.y+(b.y-a.y)*t, Z=a.z+(b.z-a.z)*t
        }, {Pitch=0, Yaw=a.yaw+yawDelta*t, Roll=0},false,{},true)
    end
    local function render()
            if not actor then return end
            if not actor:IsValid() then actor=nil; samples={}; return end
            if #samples < 2 then return end
            local target = clock:GetRealTimeSeconds(world) - 0.10
            while #samples > 2 and samples[2].time <= target do table.remove(samples,1) end
            local a,b=samples[1],samples[2]
            if a.x==b.x and a.y==b.y and a.z==b.z and a.yaw==b.yaw then
                if not b.settled then place(b,b,0); b.settled=true end
                return
            end
            local dt=math.max(0.001,b.time-a.time)
            local t=math.max(0,math.min(1+0.06/dt,(target-a.time)/dt))
            place(a,b,t)
    end
    local function push(nextActor, ctx, seq, loc, yaw)
        seq=tonumber(seq)
        local prev=samples[#samples]
        if actor~=nil and actor:IsValid() and actor:GetAddress()==nextActor:GetAddress() and prev and seq<=prev.seq then return end
        local row={x=loc.X,y=loc.Y,z=loc.Z,yaw=yaw,time=clock:GetRealTimeSeconds(ctx),seq=seq}
        if prev and prev.settled and row.x==prev.x and row.y==prev.y and row.z==prev.z and row.yaw==prev.yaw then row.settled=true end
        if not prev or not actor or not actor:IsValid() or actor:GetAddress()~=nextActor:GetAddress()
            or math.abs(prev.x-row.x)+math.abs(prev.y-row.y)+math.abs(prev.z-row.z)>500 or row.time-prev.time>0.5 then
            samples={}
            actor=nextActor
            place(row,row,0)
        end
        actor,world=nextActor,ctx
        table.insert(samples,row)
        if #samples>20 then table.remove(samples,1) end
    end
    return {push=push,render=render}
end
