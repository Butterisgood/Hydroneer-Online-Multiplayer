-- The Escape widget runs ClearDirt / ClearResources after its confirmation.
-- Both Blueprint functions filter DoNotClear before destroying world actors.
return function(seat,take,publish,playing)
    local asset="/Game/UI/UI_EscMenu.UI_EscMenu_C"
    local methods={dirt="ClearDirt",raw="ClearResources"}
    local hooked,pending={},{}
    local token,controllerAddress,lastAck=nil,nil,0
    local floor=0
    local acceptedSerial=-1
    local function reply()
        publish("cleanup.out",string.format("state %s %d %d",token,lastAck,floor))
    end
    local sent
    local function send()
        if token and pending[1] and sent~=lastAck+1 then
            sent=lastAck+1
            publish("cleanup.out",string.format("clear %s %d %s",token,sent,pending[1]))
        end
    end
    local function hook(verb)
        local path=asset..":"..methods[verb]
        if hooked[verb] then return end
        local fn=StaticFindObject(path)
        if not fn or not fn:IsValid() then return end
        RegisterHook(path,function(context)
            if not playing() then return end
            local ui=context:get()
            local owner=ui:GetOwningPlayer()
            if not owner:IsValid() or owner:GetAddress()~=controllerAddress then return end
            local open=owner.OpenUI
            if not open:IsValid() or open:GetAddress()~=ui:GetAddress() then return end
            pending[#pending+1]=verb
            send()
        end)
        hooked[verb]=true
    end
    local function apply(c,verb)
        local cls=StaticFindObject(asset)
        if not cls or not cls:IsValid() then cls=LoadAsset(asset) end
        if not cls or not cls:IsValid() then error("Escape widget class unavailable") end
        -- A fresh, detached widget gives the native function the host world
        -- context and its own confirmation canvas, without altering either UI.
        local library=StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
        local ui=library:Create(c,cls,c)
        if not ui:IsValid() or ui:GetWorld():GetAddress()~=c:GetWorld():GetAddress() then
            error("Could not create cleanup widget in the host world")
        end
        ui[methods[verb]](ui)
    end
    local function tick(c,itemVersion)
        if not playing() then return end
        local incoming=take("cleanup.in")
        if seat=="A" then
            if not token then
                token=string.format("%x-%x",os.time(),c:GetAddress())
                reply()
            end
            if not incoming or #incoming>96 then return end
            local session,sequence,verb=incoming:match("^clear ([%x%-]+) (%d+) (%a+)$")
            sequence=tonumber(sequence)
            if session~=token or sequence~=lastAck+1 or not methods[verb] then return end
            -- Record before invoking a Blueprint that may have side effects
            -- even if it raises an error partway through.
            lastAck=sequence
            local ok,err=pcall(apply,c,verb)
            floor=ok and itemVersion+1 or itemVersion
            publish("cleanup-last.txt",string.format("%d %s %s",sequence,verb,ok and "applied" or tostring(err)))
            reply()
            return ok
        end
        controllerAddress=c:GetAddress()
        hook("dirt")
        hook("raw")
        if incoming and #incoming<=96 then
            local session,ack,minVersion=incoming:match("^state ([%x%-]+) (%d+) (%d+)$")
            ack,minVersion=tonumber(ack),tonumber(minVersion)
            if session and (not token or session==token) then
                if not token then token,lastAck=session,ack
                elseif sent and ack==sent then
                    table.remove(pending,1)
                    lastAck,sent=ack,nil
                end
                if ack==lastAck then floor=math.max(floor,minVersion) end
            end
        end
        send()
    end
    return {tick=tick,allowSnapshot=function(serial)
        if pending[1] then return false end
        if not serial then return floor==0 or acceptedSerial>=floor end
        if serial<floor then return false end
        acceptedSerial=math.max(serial,acceptedSerial)
        return true
    end}
end
