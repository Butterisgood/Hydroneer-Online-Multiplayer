-- Both devices store their visible value in BP_ParentLogic.Logic. Only the
-- host invokes their click graph (including CastLogicOut and its cooldown).
return function(seat,take,publish,tracked,byAddress,playing)
    local lever,keypad="BP_LogicLever_C","BP_LogicKeypad_C"
    local gates={[lever]="CanUse?",[keypad]="Usable"}
    local controls,hooks,latest={},{},{}
    local queue={}
    local legacy={ack=0}
    local sessions={}
    local serial,revision,received=0,0,0
    local controller,released=nil,false
    local dirty,lastSend,lastRequest=true,-10,-10

    local function valid(a) return a and a:IsValid() end
    local function isKey(key) return key=="Enter" or key=="Clear" or key:match("^%d$") end
    local function input(ctx,component,_,instigator)
        if released or not playing() or not valid(controller) then return end
        local who=instigator:get()
        if not valid(who) or who:GetAddress()~=controller:GetAddress() then return end
        local actor,hit=ctx:get(),component:get()
        if not valid(actor) or not valid(hit) or not actor["PlacedDown?"] then return end
        local id=byAddress[actor:GetAddress()]
        local device=controls[id]
        if not device or tracked[id]~=device.rec then return end
        local key=hit:GetFName():ToString()
        -- Blueprint components can have upper-case object names while their
        -- reflected property is named Enter/Clear.
        if key:upper()=="ENTER" then key="Enter" elseif key:upper()=="CLEAR" then key="Clear" end
        if device.rec.class==lever then
            if hit:GetAddress()~=actor.Lever:GetAddress() then return end
            key="Lever"
        elseif not isKey(key) then return end
        serial=serial+1
        queue[#queue+1]={seq=serial,id=id,key=key}
    end
    local function register(id,rec)
        if not gates[rec.class] then return end
        local device={rec=rec}
        controls[id]=device
        dirty=true
        if seat=="B" and not hooks[rec.class] then
            local ok,err=pcall(RegisterHook,rec.asset..":LMBDownIsTarget",input)
            if not ok then publish("logic-error.txt",tostring(err)); return end
            hooks[rec.class]=true
        end
    end
    local function valueOf(a)
        local v=a.Logic
        return type(v)=="string" and v or v:ToString()
    end
    local function guard(device,a,enable)
        local gate=gates[device.rec.class]
        if enable then
            if device.restore==nil then device.restore=a[gate] end
            if a[gate] then device.restore=true; a[gate]=false end
        elseif device.restore~=nil then
            a[gate]=device.restore
            device.restore=nil
        end
    end
    local function observe(id,device,a)
        local v=valueOf(a)
        -- Empty is a real keypad entry, and leading zeroes are significant.
        if #v>9 or not v:match("^%d*$") then return end
        local state=(device.rec.class==keypad and "K" or "L")..(v=="" and "-" or v)
        if latest[id]~=state then latest[id],dirty=state,true end
    end
    local function mirror(id,device,a)
        if not hooks[device.rec.class] then return end
        guard(device,a,true)
        local state=latest[id]
        if not state or state==device.applied then return end
        local kind,v=state:sub(1,1),state:sub(2)
        if (kind=="K")~=(device.rec.class==keypad) then return end
        if v=="-" then v="" end
        a.Logic=v
        if kind=="K" then
            a:UpdateText()
        else
            -- OverrideLoaded uses a 90-degree X rotation for "1". Calling
            -- the native click or animator here would emit a second signal.
            a.Lever:K2_SetRelativeRotation({Pitch=0,Yaw=0,Roll=v=="1" and 90 or 0},false,{},false)
        end
        device.applied=state
    end
    local function withinReach(a,peer)
        if not valid(peer) then return false end
        local p,q=a:K2_GetActorLocation(),peer:K2_GetActorLocation()
        return (p.X-q.X)^2+(p.Y-q.Y)^2+(p.Z-q.Z)^2<=650^2
    end
    local function perform(c,peer,op)
        local device=controls[op.id]
        if not device or device.rec~=tracked[op.id] then return true end
        local a=device.rec.actor
        if not valid(a) or not a["PlacedDown?"] or not a["PaidFor?"] or not withinReach(a,peer) then return true end
        if device.rec.class==lever and op.key~="Lever" or device.rec.class==keypad and not isKey(op.key) then return true end
        if not a[gates[device.rec.class]] then return false end
        local button=a[op.key]
        if valid(button) then
            -- These two child graphs read the clicked component; the host
            -- player's carried tool must not substitute for the guest's hand.
            local empty=StaticFindObject("/Script/Engine.Default__Actor").Owner
            a:LMBDownIsTarget(button,empty,c)
        end
        return true
    end
    local function readSnapshot(wire)
        local rev,n,rows=wire:match("^S (%d+) (%d+);(.*)$")
        rev,n=tonumber(rev),tonumber(n)
        if not rev or rev<=received then return end
        local states={}
        for id,state in rows:gmatch("(%d+):([KL][%d%-]+);") do
            local v=state:sub(2)
            if v=="-" or (#v<=9 and v:match("^%d+$")) then states[tonumber(id)]=state end
        end
        latest,received=states,rev
        while queue[1] and queue[1].seq<=n do table.remove(queue,1); lastRequest=-10 end
        serial=math.max(serial,n)
    end
    local function consume(state,wire,c,peer)
        if wire then
            local seq,id,key=wire:match("^Q %d+ (%d+) (%d+) (%w+)$")
            if tonumber(seq)==state.ack+1 and not state.pending then state.pending={seq=tonumber(seq),id=tonumber(id),key=key} end
        end
        if state.pending and perform(c,peer,state.pending) then state.ack,state.pending,dirty=state.pending.seq,nil,true end
    end
    local function tick(c,peer)
        if released or not playing() then return end
        controller=c
        local now=os.clock()
        local party=seat=="A" and _G.HydroPeers
        local ids=party and party.ids()
        if party then
            local live={}
            for _,id in ipairs(ids) do
                live[id]=true
                if not sessions[id] then sessions[id]={ack=0}; dirty=true end
                consume(sessions[id],party.take(id,"logic.in"),c,party.pose(id))
            end
            for id in pairs(sessions) do if not live[id] then sessions[id]=nil end end
        else
            local wire=take("logic.in")
            if seat=="A" then consume(legacy,wire,c,peer) elseif wire then readSnapshot(wire) end
        end
        for id,device in pairs(controls) do
            local a=device.rec.actor
            if tracked[id]~=device.rec or not valid(a) then
                controls[id]=nil
                if seat=="A" and latest[id] then latest[id],dirty=nil,true end
            elseif a["PlacedDown?"] then
                if seat=="A" then observe(id,device,a) else mirror(id,device,a) end
            elseif seat=="A" then
                if latest[id] then latest[id],dirty=nil,true end
            else
                guard(device,a,false)
                device.applied=nil
            end
        end
        if seat=="A" and (dirty or now-lastSend>=1) then
            local rows={}
            for id,state in pairs(latest) do rows[#rows+1]=id..":"..state..";" end
            revision=revision+1
            local body=table.concat(rows)
            if party then
                for _,id in ipairs(ids) do party.publish(id,"logic.out","S "..revision.." "..sessions[id].ack..";"..body) end
            else publish("logic.out","S "..revision.." "..legacy.ack..";"..body) end
            dirty,lastSend=false,now
        elseif seat=="B" and queue[1] and now-lastRequest>=0.3 then
            local op=queue[1]
            publish("logic.out",string.format("Q %d %d %d %s",math.floor(now*1000),op.seq,op.id,op.key))
            lastRequest=now
        end
    end
    local function release()
        released=true
        if seat=="B" then
            for _,device in pairs(controls) do
                local a=device.rec.actor
                if valid(a) then guard(device,a,false) end
            end
        end
        controller,controls,queue,sessions=nil,{},{},{}
    end
    return {register=register,tick=tick,release=release}
end
