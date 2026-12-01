-- All durations are measured on the game thread. Item subphases are included
-- in the items column, so they must not be added to the subsystem totals.
return function(folder,game,system)
    local groups={"setup","menu","truck","market","dialogue","npc","items","pose","terrain","avatar","presentation"}
    local subgroups={"scan","snapshot","diagnostics"}
    local elapsed,previous,perFrame,frameItems={},{},{},{}
    local pending={}
    local hitchHeader="utc_epoch\tworld_time\tengine_frame_ms\tmod_work_ms"
    for _,key in ipairs(groups) do hitchHeader=hitchHeader.."\t"..key.."_ms" end
    for _,key in ipairs(subgroups) do hitchHeader=hitchHeader.."\titem_"..key.."_ms" end
    hitchHeader=hitchHeader.."\tlua_kib_before\tlua_kib_after"
    local heapBefore=0
    local firstTime,firstFrame,phase
    local worstTick=0
    local function reset()
        for _,key in ipairs(groups) do elapsed[key]=0 end
        local items=_G.HydroItemPerf or {}
        for _,key in ipairs(subgroups) do previous[key]=items[key] or 0 end
        worstTick=0
    end
    reset()
    local function mark(key,start)
        local now=os.clock()
        local duration=now-start
        elapsed[key]=elapsed[key]+duration
        perFrame[key]=(perFrame[key] or 0)+duration
        return now
    end
    local function beginFrame()
        heapBefore=collectgarbage("count")
        for _,key in ipairs(groups) do perFrame[key]=0 end
        local items=_G.HydroItemPerf or {}
        for _,key in ipairs(subgroups) do frameItems[key]=items[key] or 0 end
        return os.clock()
    end
    local function endFrame(start,now,c)
        local work=(os.clock()-start)*1000
        local dt=game:GetWorldDeltaSeconds(c)*1000
        if work<16 and dt<33.3 then return end
        local row={string.format("%d\t%.3f\t%.2f\t%.2f",os.time(),now,dt,work)}
        for _,key in ipairs(groups) do row[#row+1]=string.format("%.2f",perFrame[key]*1000) end
        local items=_G.HydroItemPerf or {}
        for _,key in ipairs(subgroups) do
            row[#row+1]=string.format("%.2f",((items[key] or 0)-frameItems[key])*1000)
        end
        row[#row+1]=string.format("%.0f\t%.0f",heapBefore,collectgarbage("count"))
        pending[#pending+1]=table.concat(row,"\t")
    end
    local function finishTick(start)
        worstTick=math.max(worstTick,os.clock()-start)
    end
    local function sample(c,currentPhase)
        local now=game:GetRealTimeSeconds(c)
        if currentPhase~=phase or now<firstTime then
            firstTime,firstFrame,phase=now,system:GetFrameCount(),currentPhase
            reset()
            return
        end
        local seconds=now-firstTime
        if seconds<1 then return end
        local frame=system:GetFrameCount()
        local frames=frame-firstFrame
        local fps=frames/seconds
        if #pending>0 then
            local hitch=io.open(folder.."/hitches.tsv","a")
            if hitch then
                if hitch:seek("end")==0 then hitch:write(hitchHeader,"\n") end
                hitch:write(table.concat(pending,"\n"),"\n")
                hitch:close()
            end
            pending={}
        end
        local file=io.open(folder.."/fps.tsv","a")
        if file then
            file:write(string.format("%.3f\t%s\t%d\t%.3f\t%.1f\t%.1f\n",
                now,phase,frames,seconds,fps,elapsed.items*1000))
            file:close()
        end
        file=io.open(folder.."/network-work.tsv","a")
        if file then
            if file:seek("end")==0 then
                file:write("utc_epoch\tphase\tseconds\tfps")
                for _,key in ipairs(groups) do file:write("\t",key,"_ms") end
                for _,key in ipairs(subgroups) do file:write("\titem_",key,"_ms") end
                file:write("\tmax_update_ms\n")
            end
            file:write(string.format("%d\t%s\t%.3f\t%.2f",os.time(),phase,seconds,fps))
            for _,key in ipairs(groups) do file:write(string.format("\t%.2f",elapsed[key]*1000)) end
            local items=_G.HydroItemPerf or {}
            for _,key in ipairs(subgroups) do
                file:write(string.format("\t%.2f",((items[key] or 0)-previous[key])*1000))
            end
            file:write(string.format("\t%.2f\n",worstTick*1000))
            file:close()
        end
        firstTime,firstFrame=now,frame
        reset()
    end
    return {mark=mark,finishTick=finishTick,sample=sample,beginFrame=beginFrame,endFrame=endFrame}
end
