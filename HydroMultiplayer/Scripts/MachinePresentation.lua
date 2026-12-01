-- The production gates in MachineAuthority stay closed. The cook uses a mix of
-- motor timers, animated materials, timelines and AC_Animator mesh curves.
local kind={
    BP_DrillT1_C="drill",BP_DrillT2_C="drill",BP_DrillT3_C="drill",BP_LavaDrill_C="drill",
    BP_LavaDrillHeavy_C="heavyDrill",BP_HarvesterT1_C="drums",BP_HarvesterT2_C="drums",
    BP_HarvesterT3_C="t3",BP_LavaHarvester_C="chomper",BP_LavaHarvesterHeavy_C="heavyHarvester",
    BP_LogicCompressor_C="compressor",BP_HookLogicSaw_C="saw",BP_Mill_C="mill",
}
-- Only these cooked animator/mesh/curve combinations can be played by a peer.
local curves={"C_Mov_RamDrill","C_Mov_CompressorPiston","C_Rot_LavaHarvesterChomp",
    "C_Mov_LavaDrillHuge","C_Rot_LavaDrillHuge1","C_Rot_LavaDrillHuge2","C_Rot_LavaDrillHuge3",
    "C_Mov_LavaDrillHugeBit","C_Rot_LavaDrillHugeBit"}
local clips={
    BP_DrillT1_C={{"AC_Animator1","Ram",1,0}},
    BP_LogicCompressor_C={{"AC_Animator","Piston",2,0}},
    BP_LavaHarvester_C={{"AC_Animator","Chomp",0,3},{"AC_Animator1","Chomp1",0,3}},
    BP_LavaDrillHeavy_C={
        {"AC_Animator1","DrillTop",4,5},{"AC_Animator1","DrillTop",4,6},{"AC_Animator1","DrillTop",4,7},
        {"AC_Animator2","DrillBit",8,9},{"AC_Animator2","DrillBit2",8,9},{"AC_Animator2","DrillBit3",8,9},
    },
}
local animatorPath="/Game/BPI_AC/AC_Animator.AC_Animator_C:PlayAnimation"
local grinderPlus,grinderMinus="GrinderDisk ( Rot Z+ )","GrinderDisk1 ( Rot Z- )"
local function valid(a) return a and a:IsValid() end
local function name(a) if valid(a) then return a:GetFName():ToString() end end
local function material(a,mesh,slot) return name(a[mesh]:GetMaterial(slot)) end

return function(seat,take,publish,tracked,byAddress,playing,belts)
    local devices,latest,assets={},{},{}
    local timer=StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
    local empty=StaticFindObject("/Script/Engine.Default__Actor").Owner
    local host=seat=="A"
    local released,hooked=false,false
    local hookPre,hookPost
    local sequence,revision,received,lastCheck,lastSend=0,0,0,-10,-10
    local function asset(folder,label)
        if not label then return empty end
        if not valid(assets[label]) then assets[label]=StaticFindObject(folder..label.."."..label) end
        return assets[label]
    end
    local function curve(index) return asset("/Game/Curves/Animations/",curves[index]) end
    local function capture(ctx,seconds,mesh,movement,rotation,optimize)
        if released or not playing() then return end
        local animator=ctx:get()
        if not valid(animator) then return end
        local a=animator:GetOwner()
        if not valid(a) then return end
        local id=byAddress[a:GetAddress()]
        local dev=devices[id]
        if not dev or dev.rec~=tracked[id] or not dev.clips then return end
        local target=mesh:get()
        if not valid(target) then return end
        local duration=seconds:get()
        if not (duration>0 and duration<=120) then return end
        local move,rot=name(movement:get()),name(rotation:get())
        for index,clip in ipairs(dev.clips) do
            if move==curves[clip[3]] and rot==curves[clip[4]]
                and animator:GetAddress()==a[clip[1]]:GetAddress() and target:GetAddress()==a[clip[2]]:GetAddress() then
                sequence=sequence+1
                dev.pulses[clip[1]]={seq=sequence,clip=index,ms=math.max(1,math.floor(duration*1000+0.5)),
                    optimize=optimize:get() and 1 or 0,untilTime=os.clock()+duration}
                return
            end
        end
    end
    local function register(id,rec)
        belts.register(id,rec)
        local k=kind[rec.class]
        if not k then return end
        devices[id]={rec=rec,kind=k,clips=clips[rec.class],pulses={},seen={}}
        if host and clips[rec.class] and not hooked then
            local ok,pre,post=pcall(RegisterHook,animatorPath,capture)
            hooked=ok
            if ok then hookPre,hookPost=pre,post else publish("machine-error.txt",tostring(pre)) end
        end
    end
    local function running(k,a)
        if k=="drill" then return material(a,"Light",1)=="M_PilotLightOn" end
        if k=="drums" then return timer:K2_IsTimerActive(a,"Spinner") end
        if k=="t3" then return material(a,"Drum3",1)=="M_Harvester_Tier3_Disk_On" end
        if k=="chomper" then return material(a,"MiddleDrum",0)=="M_LavaHarvesterDrumSpin" end
        if k=="heavyHarvester" then return a["Water?"] and a.AC_Durability.Durability>=0.01 end
        if k=="saw" then return timer:K2_IsTimerActive(a,"SpinTimer") end
        if k=="mill" then return material(a,grinderPlus,0)=="M_SeedMill_DrumSpin" end
        return false
    end
    local function motor(dev,a,on)
        local k=dev.kind
        if k=="heavyHarvester" then
            if on then a:StartSpin() else a:StopSpin() end
        elseif running(k,a)~=on then
            if k=="drill" then a:ToggleLight(on)
            elseif k=="drums" or k=="t3" or k=="chomper" then a:ToggleHarvester(on)
            elseif k=="saw" then a:AnimateSaw(on)
            elseif k=="mill" then
                local folder="/Game/Meshes/UsedItems/Build/Cooking+Farming/"
                local plus=asset(folder,on and "M_SeedMill_DrumSpin" or "M_SeedMill_DrumStill")
                local minus=asset(folder,on and "M_SeedMill_DrumSpin1" or "M_SeedMill_DrumStill")
                if valid(plus) and valid(minus) then
                    a[grinderPlus]:SetMaterial(0,plus)
                    a[grinderMinus]:SetMaterial(0,minus)
                    if on then a.S_SeedMill_Idle:Play(0) else a.S_SeedMill_Idle:Stop() end
                end
            end
        end
        dev.on=on
    end
    local function snapshot(dev,a,now)
        local on
        if dev.kind=="drill" then on=a["Drilling?"]
        else on=running(dev.kind,a) end
        local state=on and "1" or "0"
        if dev.kind=="compressor" then
            local t=a.DoorMovement
            state=string.format("%d,%d",t:IsPlaying() and 1 or 0,math.floor(t:GetPlaybackPosition()*1000+0.5))
        end
        -- Keep stable ordering for machines with concurrent piston animations.
        if not next(dev.pulses) then return state end
        local pulses={}
        for key,p in pairs(dev.pulses) do
            if now<=p.untilTime then pulses[#pulses+1]=string.format(" %d,%d,%d,%d",p.seq,p.clip,p.ms,p.optimize)
            else dev.pulses[key]=nil end
        end
        table.sort(pulses)
        return state..table.concat(pulses)
    end
    local function mirror(dev,a,state,now)
        local status,pulses=state:match("^([%d,]+)(.*)$")
        if not status then return end
        if dev.kind=="compressor" then
            local flag,pos=status:match("^([01]),(%d+)$")
            local t=a.DoorMovement
            if not flag or not valid(t) then return end
            pos=math.min(tonumber(pos)/1000,t:GetTimelineLength())
            -- The timeline update only sets the shader values on DoorL/DoorR.
            -- Apply a newly received cursor once so repeated samples advance.
            if dev.cursor~=status or (flag=="0" and t:IsPlaying()) then
                if flag=="0" then t:Stop() end
                if flag=="0" or not t:IsPlaying() or math.abs(t:GetPlaybackPosition()-pos)>0.18 then
                    t:SetPlaybackPosition(pos,false,true)
                end
                if flag=="1" and not t:IsPlaying() then t:Play() end
                dev.cursor=status
            end
        elseif status=="0" or status=="1" then
            local on=status=="1"
            if dev.on~=on or now>=(dev.nextAudit or 0) then
                motor(dev,a,on)
                dev.nextAudit=now+1
            end
        else return end
        if not dev.clips then return end
        for serial,index,ms,optimize in pulses:gmatch(" (%d+),(%d+),(%d+),([01])") do
            local clip=dev.clips[tonumber(index)]
            serial,ms=tonumber(serial),tonumber(ms)
            if clip and ms>=1 and ms<=120000 and serial>(dev.seen[clip[1]] or 0) then
                local move,rot=curve(clip[3]),curve(clip[4])
                if (clip[3]==0 or valid(move)) and (clip[4]==0 or valid(rot)) then
                    a[clip[1]]:PlayAnimation(ms/1000,a[clip[2]],move,rot,optimize=="1")
                    dev.seen[clip[1]]=serial
                end
            end
        end
    end
    local function stop(dev,a)
        if dev.on then motor(dev,a,false) end
        if dev.cursor and dev.kind=="compressor" and valid(a.DoorMovement) then
            a.DoorMovement:Stop()
            a.DoorMovement:SetPlaybackPosition(0,false,true)
        end
        dev.on,dev.cursor=nil,nil
    end
    local function tick()
        local now=os.clock()
        if released or not playing() or now-lastCheck<0.10 then return end
        lastCheck=now
        if host then
            if not _G.HydroPeers then belts.acknowledge(take("machine.in")) end
        else
            local wire=take("machine.in")
            local rev,body
            if wire then rev,body=wire:match("^M (%d+);(.*)$") end
            if rev and tonumber(rev)>received then
                local boundary=body:find("|",1,true)
                if boundary then
                    local ack=belts.read(body:sub(boundary+1))
                    if ack then publish("machine.out",ack) end
                    body=body:sub(1,boundary-1)
                end
                local states={}
                for id,state in body:gmatch("(%d+):([%d ,]+);") do states[tonumber(id)]=state end
                received,latest=tonumber(rev),states
            end
        end
        local dirty=false
        for id,dev in pairs(devices) do
            local a=dev.rec.actor
            if tracked[id]~=dev.rec or not valid(a) then
                devices[id]=nil
                if host and latest[id] then latest[id],dirty=nil,true end
            elseif a["PlacedDown?"] then
                if host then
                    local state=snapshot(dev,a,now)
                    if latest[id]~=state then latest[id],dirty=state,true end
                elseif latest[id] then mirror(dev,a,latest[id],now)
                elseif dev.on~=nil or dev.cursor then stop(dev,a) end
            elseif host then
                if latest[id] then latest[id],dirty=nil,true end
                dev.pulses={}
            elseif dev.on~=nil or dev.cursor then stop(dev,a) end
        end
        local beltKeyframe=belts.tick(now)
        if host and (dirty or beltKeyframe or now-lastSend>=2) then
            local rows={}
            for id,state in pairs(latest) do rows[#rows+1]=id..":"..state..";" end
            revision=revision+1
            -- Both transports keep only the newest unread mailbox. A later
            -- piston sample must still contain any unacknowledged belt change.
            publish("machine.out","M "..revision..";"..table.concat(rows)..belts.payload(beltKeyframe or _G.HydroPeers~=nil))
            lastSend=now
        end
    end
    local function release()
        released=true
        belts.release()
        if hooked and hookPre and hookPost and UnregisterHook then
            pcall(UnregisterHook,animatorPath,hookPre,hookPost)
        end
        if not host then
            for id,dev in pairs(devices) do
                local a=dev.rec.actor
                if tracked[id]==dev.rec and valid(a) then stop(dev,a) end
            end
        end
        devices,latest,assets={},{},{}
    end
    return {register=register,tick=tick,release=release}
end
