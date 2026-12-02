-- Read the driver's clock on a short interpolation buffer. Between adjacent
-- samples Hermite interpolation uses the chassis velocities at both ends.
return function()
    local rows,offset={},nil
    local previousArrival,jitter,playbackTime=nil,0,nil
    local function reset()
        rows,offset={},nil
        previousArrival,jitter,playbackTime=nil,0,nil
    end
    local function push(b,arrival)
        local stamp=b[17] or arrival
        local prev=rows[#rows]
        if prev and stamp==prev.time then return end
        if prev and (stamp<prev.time or stamp-prev.time>0.5 or
            (prev.body[1]-b[1])^2+(prev.body[2]-b[2])^2+(prev.body[3]-b[3])^2>700^2) then reset() end
        if prev and previousArrival then
            local variation=math.abs((arrival-previousArrival)-(stamp-prev.time))
            jitter=jitter*0.85+math.min(variation,0.1)*0.15
        end
        previousArrival=arrival
        local delay=arrival-stamp
        offset=offset and math.min(delay,offset+0.00015) or delay
        rows[#rows+1]={time=stamp,body=b}
        if #rows>12 then table.remove(rows,1) end
    end
    local function sample(now)
        if #rows==0 then return end
        local time=math.max(playbackTime or -math.huge,now-offset-0.105-math.min(jitter*2,0.065))
        playbackTime=time
        while #rows>2 and time>=rows[2].time do table.remove(rows,1) end
        local left,right=rows[1],rows[2]
        local a=left.body
        if time<=left.time then return a end
        if not right or time>=right.time then
            local endFrame=right or left
            local b=endFrame.body
            local dt=math.min(0.085,time-endFrame.time)
            local result={b[1]+dt*b[10],b[2]+dt*b[11],b[3]+dt*b[12],b[4],b[5]+dt*b[16],b[6]}
            result[8]=b[8]
            if b[25] then
                for i=18,21 do
                    local spin=0
                    if right and a[25] then
                        spin=((b[i]-a[i]+180)%360-180)/(right.time-left.time)
                    end
                    result[i]=(b[i]+spin*dt+180)%360-180
                    result[i+4]=b[i+4]
                end
            end
            return result
        end
        local b=right.body
        local span=right.time-left.time
        local u=(time-left.time)/span
        local blend=u*u*(3-2*u)
        local v0=span*u*(1-u)^2
        local v1=span*u*u*(u-1)
        local result={}
        for i=1,3 do result[i]=a[i]+(b[i]-a[i])*blend+v0*a[i+9]+v1*b[i+9] end
        for i=4,6 do result[i]=a[i]+((b[i]-a[i]+180)%360-180)*u end
        result[8]=a[8]+(b[8]-a[8])*u
        if a[25] and b[25] then
            for i=18,21 do
                result[i]=a[i]+((b[i]-a[i]+180)%360-180)*u
                result[i+4]=a[i+4]+(b[i+4]-a[i+4])*u
            end
        end
        return result
    end
    return {push=push,sample=sample,reset=reset}
end
