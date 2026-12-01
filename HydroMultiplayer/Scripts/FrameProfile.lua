-- Collect engine frame intervals and time spent inside the active voxel reader.
-- One profile runs on the game thread. No extra game or desktop capture is needed.
local function upvalue(fn,key)
    if type(fn)~="function" then return end
    for i=1,128 do
        local name,value=debug.getupvalue(fn,i)
        if not name then return end
        if name==key then return value,i end
    end
end
local function terrainReader()
    if _G.HydroTerrainReader then return _G.HydroTerrainReader end
    -- Clients already in play predate the live sampler setter. Locate only the
    -- verified mod-owned closure and leave its pending patches and IDs intact.
    for level=2,20 do
        local info=debug.getinfo(level,"Sf")
        if not info then break end
        if info.source:match("[/\\]main%.lua$") then
            local terrain=upvalue(info.func,"terrain")
            local observe=upvalue(terrain,"observe")
            local sample=upvalue(observe,"sample")
            local fn,i=upvalue(sample,"reader")
            if type(fn)=="function" and debug.getinfo(sample,"S").source:match("[/\\]WorldEdits%.lua$") then
                _G.HydroTerrainReader={get=function() return select(2,debug.getupvalue(sample,i)) end,
                    set=function(nextReader) assert(debug.setupvalue(sample,i,nextReader)=="reader") end}
                return _G.HydroTerrainReader
            end
        end
    end
    error("This client has no supported live voxel reader")
end
local function percentile(values,q)
    return values[math.max(1,math.ceil(#values*q))] or 0
end
return function(mode,ticket,c,publish)
    local access=terrainReader()
    local sys=StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
    local game=StaticFindObject("/Script/Engine.Default__GameplayStatics")
    local session=rawget(_G,"HydroFrameProfile")
    if not session then
        session={}
        _G.HydroFrameProfile=session
        RegisterHook("/Script/Engine.Actor:FlushNetDormancy",function(ctx)
            local run=session.run
            if not run or ctx:get():GetAddress()~=session.driver:GetAddress() then return end
            local frame=sys:GetFrameCount()
            if frame==run.last then return end
            run.last=frame
            local dt=game:GetWorldDeltaSeconds(session.driver)*1000
            local t=game:GetRealTimeSeconds(session.driver)
            run.frames[#run.frames+1]=dt
            if dt>=33.33 then run.slow=run.slow+1 end
            if dt>=50 then run.hitches=run.hitches+1 end
            if t<run.finish then return end
            session.run=nil
            sys:K2_ClearTimer(session.driver,"FlushNetDormancy")
            access.set(run.reader)
            table.sort(run.frames);table.sort(run.calls)
            local held=run.controller.CarryingItem
            local heldAtEnd=held:IsValid() and held:GetClass():GetFName():ToString() or "none"
            local report=string.format('{"seat":"%s","phase":"%s","heldStart":"%s","heldEnd":"%s","seconds":%.3f,"fps":%.2f,"sampledFrames":%d,"p50Ms":%.2f,"p95Ms":%.2f,"p99Ms":%.2f,"worstMs":%.2f,"over33ms":%d,"over50ms":%d,"voxelCalls":%d,"voxelMs":%.1f,"maxVoxelMs":%.1f}',
                os.getenv("HYDRONEER_PLAY_SEAT"),run.mode,run.held,heldAtEnd,t-run.start,(frame-run.first)/(t-run.start),
                #run.frames,percentile(run.frames,0.50),percentile(run.frames,0.95),percentile(run.frames,0.99),
                percentile(run.frames,1),run.slow,run.hitches,#run.calls,run.total,percentile(run.calls,1))
            run.publish("frames-"..run.ticket..".json",report)
        end)
    end
    assert(not session.run,"A frame profile is already running")
    if not session.driver or not session.driver:IsValid() then
        session.driver=c:GetWorld():SpawnActor(StaticFindObject("/Script/Engine.Actor"),{X=0,Y=0,Z=0},{Pitch=0,Yaw=0,Roll=0})
        session.driver:SetActorEnableCollision(false)
    end
    local current=access.get()
    if mode=="upgrade" then
        current=assert(package.loadlib(os.getenv("HYDRONEER_MOD_SCRIPTS").."/VoxelPatchBatch.dll","sample_plot"))
    end
    local start=game:GetRealTimeSeconds(c)
    local handle={reader=current,start=start,finish=start+8,first=sys:GetFrameCount(),frames={},calls={},
        total=0,slow=0,hitches=0,mode=mode,controller=c,ticket=ticket,publish=publish}
    local held=c.CarryingItem
    handle.held=held:IsValid() and held:GetClass():GetFName():ToString() or "none"
    access.set(function()
        local t=os.clock();current()
        local ms=(os.clock()-t)*1000
        handle.calls[#handle.calls+1]=ms;handle.total=handle.total+ms
    end)
    session.run=handle
    sys:K2_SetTimer(session.driver,"FlushNetDormancy",0.008,true,0,0)
end
