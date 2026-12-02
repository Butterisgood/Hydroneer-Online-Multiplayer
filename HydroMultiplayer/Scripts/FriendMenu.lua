-- The title screen and the play world have separate widget/controller lifetimes.
-- Observe the native host load. Only install gameplay hooks once travel finishes.
return function(scripts,managedFolder,startPlaySession,log)
    local folder,role,pendingSince,started,selected,advanceLoad,ui
    local test=managedFolder and os.getenv("HYDRONEER_MENU_TEST")=="1"
    local function guestSlot(slot)
        local suffix=slot:match("^FriendGuest_([0-9a-f]+)$")
        if suffix then return #suffix==12 end
        local label,token=slot:match("^FriendGuest_([A-Za-z0-9 _%-]+)_([0-9a-f]+)$")
        return label and #label<=36 and #token==12
    end
    local function read(dir,name)
        if not dir then return end
        local f=io.open(dir.."/"..name,"rb")
        if not f then return end
        local value=f:read("*l")
        f:close()
        return value and value:gsub("\r$","")
    end
    local function write(dir,name,value)
        local path=dir.."/"..name
        local f=assert(io.open(path..".new","wb"))
        assert(f:write(value))
        assert(f:close())
        os.remove(path)
        assert(os.rename(path..".new",path))
    end
    local function message(value,busy,percent)
        ui.status(value,percent)
        ui.busy(busy)
    end
    local function action(which,controller,menu,slot,creative,clearResources,invite,transport)
        if which~="host" and which~="join" then return end
        if started then
            message("Restart Hydroneer to open another multiplayer session.",false)
            return
        end
        if role then return end
        if which=="host" and (type(slot)~="string" or #slot==0 or slot:find('[%c/\\:*?"<>|]') or slot=="." or slot=="..") then
            message("Choose a local save from Continue to host it.",false)
            return
        end
        local begin,err=package.loadlib(scripts.."/MenuSession.dll",which.."_menu")
        if not begin then
            log(tostring(err))
            message("Run multiplayer Setup on this PC, then try again.",false)
            return
        end
        if managedFolder then
            for _,name in ipairs({"friend-status.txt","friend-load.txt","friend-world.txt","friend-ui-host.txt","friend-ui-invite.txt"}) do
                os.remove(managedFolder.."/"..name)
            end
        end
        begin()
        folder=os.getenv("HYDRONEER_DIAGNOSTICS_DIR")
        if os.getenv("HYDRONEER_MENU_STARTED")~="1" or not folder then
            message("Run multiplayer Setup on this PC, then try again.",false)
            return
        end
        role,selected,pendingSince=which,slot,os.time()
        if which=="host" then
            write(folder,"friend-options.txt",clearResources and "clear-resources" or "keep-resources")
            write(folder,"friend-ui-host.txt",transport)
            write(folder,"friend-world.txt",slot)
            write(folder,"load-status.txt","Loading "..slot)
        elseif invite then
            write(folder,"friend-ui-invite.txt",invite)
        end
        message(which=="host" and "Opening your selected world." or "Checking your host's invite.",true)
    end
    ui=dofile(scripts.."/MultiplayerMenu.lua")(action)
    local function fail(detail)
        role,selected,advanceLoad,pendingSince=nil,nil,nil,nil
        message(detail,false)
        log(detail)
    end
    local function poll(c)
        local wire=read(folder,"friend-status.txt")
        local status,detail=(wire or ""):match("^(%u+) (.*)$")
        if status=="ERROR" or status=="CANCELLED" then
            fail(detail)
            return
        end
        if not advanceLoad then
            local entry=read(folder,"friend-load.txt")
            if not entry then
                if status then message(detail,true,tonumber(detail:match("(%d+%.?%d*)%s*%%")))
                elseif os.time()-pendingSince>=15 then fail("The multiplayer helper did not start. Run Setup and try again.") end
                return
            end
            local seat,slot=entry:match("^([AB]) (.+)$")
            if not slot or (role=="host" and (seat~="A" or selected~=slot)) or
                (role=="join" and (seat~="B" or not guestSlot(slot))) then
                fail("The multiplayer helper returned a different world. Restart Hydroneer and choose the session again.")
                return
            end
            selected=slot
            os.remove(folder.."/friend-load.txt")
            local function publish(name,value)
                if name~="load-status.txt" or value~="Ready "..slot then write(folder,name,value) end
            end
            local guest=role=="join"
            advanceLoad=dofile(scripts.."/SavedWorld.lua")(slot,false,guest and read(folder,"friend-mode.txt")=="creative",
                publish,not guest,guest and read(folder,"friend-options.txt")=="clear-resources")
            if guest then message("Opening the downloaded world.",true) end
        end
        if not c or not c:IsValid() or not advanceLoad(c) then return end
        local seat=role=="host" and "A" or "B"
        -- Only signal the worker once the mod has attached to the playable world.
        role,advanceLoad,started=nil,nil,true
        local setSeat=assert(package.loadlib(scripts.."/MenuSession.dll",seat=="A" and "host_seat" or "guest_seat"))
        setSeat()
        startPlaySession(folder,seat)
        write(folder,"load-status.txt","Ready "..selected)
        log("Multiplayer attached to "..selected)
        message("Restart Hydroneer to open another multiplayer session.",false)
    end
    local lastError
    return function()
        local ok,err=xpcall(function()
            if not role and not ui.needsTick() then return end
            local c=FindFirstOf("PlayerController")
            -- Apply the last transfer progress or error even while the worker
            -- is running. Save loading may retire c and the title in poll().
            if c and c:IsValid() and ui.needsTick() then ui.tick(c) end
            if role then poll(c); return end
            if not c or not c:IsValid() then return end
            if test then
                local cmd=read(managedFolder,"menu-test.request")
                if cmd and (ui.inspect()=="main" or ui.inspect()=="multiplayer") then
                    os.remove(managedFolder.."/menu-test.request")
                    local slot=cmd:match("^host (.+)$")
                    if slot then ui.testHost(slot)
                    elseif cmd=="join" then ui.testJoin(read(managedFolder,"test-join.txt")) end
                end
            end
        end,debug.traceback)
        if not ok and tostring(err)~=lastError then
            lastError=tostring(err)
            log(lastError)
            if folder then write(folder,"friend-menu-error.txt",lastError) end
        end
    end,function() return role~=nil or ui.needsTick() end
end
