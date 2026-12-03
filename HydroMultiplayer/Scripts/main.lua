local scripts=os.getenv("HYDRONEER_MOD_SCRIPTS") or debug.getinfo(1,"S").source:match("^@(.+)[/\\][^/\\]+$")
local gameEvents=dofile(scripts.."/GameEvents.lua")

local function log(message)
    print("[HydroMultiplayer] " .. message .. "\n")
end

local function collectPositions()
    local positions = {}
    for _, controller in ipairs(FindAllOf("PlayerController") or {}) do
        if controller:IsValid() and controller:IsLocalController() then
            local pawn = controller.Pawn
            if pawn:IsValid() then
                local pos = pawn:K2_GetActorLocation()
                local coords = string.format("X %.1f   Y %.1f   Z %.1f", pos.X, pos.Y, pos.Z)
                log(pawn:GetFullName() .. "  " .. coords)
                table.insert(positions, coords)
            end
        end
    end
    return positions
end

local function showPositions()
    local ok, positions = pcall(collectPositions)
    local lines = {}
    if ok then
        for index, coords in ipairs(positions) do
            table.insert(lines, string.format("Local pawn %d   %s", index, coords))
        end
        if #lines == 0 then
            lines[1] = "No local pawn. Load a world and press F3 again."
        end
    else
        log(tostring(positions))
        lines[1] = "Position lookup failed. See UE4SS.log for details."
    end
    log(table.concat(lines, " | "))
    -- Only fixed labels and formatted numbers enter the PowerShell expression.
    local body = "'" .. table.concat(lines, "' + [Environment]::NewLine + '") .. "'"
    local command = [[start "" /b powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden -Command "]]
        .. [[$shell = New-Object -ComObject WScript.Shell; $null = $shell.Popup((]]
        .. body .. [[), 8, 'Hydroneer multiplayer diagnostics', 4096)"]]
    os.execute(command)
end
log("Client mod loaded. Press F3 for multiplayer diagnostics.")

-- Each managed game process inherits a private mailbox from its launcher.
local mailbox = os.getenv("HYDRONEER_DIAGNOSTICS_DIR")
if not os.getenv("HYDRONEER_PLAY_SEAT") then
    RegisterKeyBind(Key.F3,function() ExecuteInGameThread(showPositions) end)
end
if mailbox and mailbox ~= "" then
    local requestPath = mailbox .. "\\positions.request"
    local pending = false
    LoopAsync(250, function()
        if pending then return false end
        local request = io.open(requestPath, "r")
        if not request then return false end
        local ticket = request:read("*l")
        local step = request:read("*l") == "step"
        request:close()
        if not os.remove(requestPath) then return false end
        if not ticket or #ticket ~= 32 or not ticket:match("^%x+$") then return false end
        pending = true
        ExecuteInGameThread(function()
            local ok, positions = pcall(function()
                if step then
                    assert(os.getenv("HYDRONEER_MOVEMENT_TEST") == "1", "Movement test mode required")
                    for _, c in ipairs(FindAllOf("PlayerController") or {}) do
                        if c:IsValid() and c:IsLocalController() and c.Pawn:IsValid() then
                            local p = c.Pawn:K2_GetActorLocation()
                            assert(c.Pawn:K2_SetActorLocation({X=p.X+100, Y=p.Y, Z=p.Z}, false, {}, true), "Step failed")
                            break
                        end
                    end
                end
                return collectPositions()
            end)
            local result
            if ok then
                result = #positions > 0 and table.concat(positions, "\n") or "No local pawn."
            else
                result = "Position lookup failed: " .. tostring(positions)
            end
            local path = mailbox .. "\\" .. ticket
            local file = io.open(path .. ".tmp", "w")
            if file then
                file:write(result, "\n")
                file:close()
                os.rename(path .. ".tmp", path .. ".reply")
            end
            pending = false
        end)
        return false
    end)
    log("Local position requests enabled.")
end

local marker
local function applyPeer(x, y, z)
    local pos = {X=x, Y=y, Z=z}
    if not marker or not marker:IsValid() then
        local c = FindFirstOf("PlayerController")
        assert(c and c:IsValid(), "No controller")
        local mesh = LoadAsset("/Engine/BasicShapes/Cube.Cube")
        assert(mesh and mesh:IsValid(), "Cube unavailable")
        local actor = c:GetWorld():SpawnActor(StaticFindObject("/Script/Engine.StaticMeshActor"), pos, {Pitch=0,Yaw=0,Roll=0})
        assert(actor and actor:IsValid(), "Spawn failed")
        actor:SetActorEnableCollision(false)
        actor.StaticMeshComponent:SetMobility(2)
        assert(actor.StaticMeshComponent:SetStaticMesh(mesh), "Mesh assignment failed")
        if os.getenv("HYDRONEER_OBSERVE_TEST") == "1" then
            local camera = c:GetWorld():SpawnActor(StaticFindObject("/Script/Engine.CameraActor"),
                {X=x+100,Y=y-550,Z=z+120}, {Pitch=-12,Yaw=90,Roll=0})
            assert(camera and camera:IsValid(), "Test camera unavailable")
            StaticFindObject("/Script/UMG.Default__WidgetLayoutLibrary"):RemoveAllWidgets(c)
            c:SetViewTargetWithBlend(camera, 0, 0, 0, false)
        end
        marker = actor
    end
    marker:K2_SetActorLocation(pos, false, {}, true)
    local actual = marker:K2_GetActorLocation()
    if os.getenv("HYDRONEER_OBSERVE_TEST") == "1" then
        ExecuteWithDelay(100, function()
            ExecuteInGameThread(function()
                local c = FindFirstOf("PlayerController")
                if c and c:IsValid() then
                    StaticFindObject("/Script/Engine.Default__KismetSystemLibrary"):ExecuteConsoleCommand(c, "shot", c)
                end
            end)
        end)
    end
    return string.format("%.1f %.1f %.1f", actual.X, actual.Y, actual.Z)
end

-- Accept one numeric peer sample at a time and acknowledge it on the game thread.
if mailbox and mailbox ~= "" then
    LoopAsync(100, function()
        local path = mailbox .. "\\peer.sample"
        local file = io.open(path, "r")
        if not file then return false end
        local line = file:read(160) or ""
        file:close()
        if not os.remove(path) then return false end
        local id, sx, sy, sz = line:match("^(%x+) ([-%d.]+) ([-%d.]+) ([-%d.]+)$")
        local x, y, z = tonumber(sx), tonumber(sy), tonumber(sz)
        if not id or #id ~= 32 or not x or not y or not z then return false end
        ExecuteInGameThread(function()
            local ok, result = pcall(applyPeer, x, y, z)
            if not ok then log(tostring(result)) end
            local ack = mailbox .. "\\" .. id
            local f = io.open(ack .. ".tmp", "w")
            if f then
                f:write(ok and (id .. " " .. result) or tostring(result))
                f:close()
                os.rename(ack .. ".tmp", ack .. ".accepted")
            end
        end)
        return false
    end)
end




local function startPlaySession(mailbox,seat,scripts,friendWorldLoaded)


    local clips = {
        idle="BasePoses/ALS_N_Pose",
        walk="Locomotion/ALS_N_Walk_F",
        back="Locomotion/ALS_N_Walk_B",
        run="Locomotion/ALS_N_Run_F",
        air="InAir/ALS_N_FallLoop"
    }
    local function motion(pawn)
        local v=pawn:GetVelocity()
        if pawn.CharacterMovement:IsFalling() then return "air" end
        local speed=v.X*v.X+v.Y*v.Y
        if speed<16 then return "idle" end
        local forward=pawn:GetActorForwardVector()
        if v.X*forward.X+v.Y*forward.Y< -5 then return "back" end
        return speed>250*250 and "run" or "walk"
    end
    local arranged = false
    -- Track the authoritative world from the moment the host can play. The
    -- guest can spend minutes fetching its starting save before the handshake.
    local hosting=friendWorldLoaded and seat=="A"
    local captureInitialItems=hosting
    local disconnected, menuSeen = false, false
    local sessionWorld,sessionController,resumePolling
    local driver,driverAddress,heartbeat
    local serial = 0
    local lastError = ""
    local peers
    local function diskTake(name)
        local path = mailbox .. "\\" .. name
        local f = io.open(path, "r")
        if not f then return end
        local line = f:read("*l")
        f:close()
        os.remove(path)
        return line
    end
    local function take(name)
        if peers and (name=="peer.pose" or name=="look.in") then return peers.take("2",name) end
        return diskTake(name)
    end
    local function publish(name, value)
        local path = mailbox .. "\\" .. name
        local f = io.open(path .. ".new", "w")
        if not f then return end
        f:write(value)
        f:close()
        os.remove(path)
        os.rename(path .. ".new", path)
        if captureInitialItems and name=="items.out" then
            captureInitialItems=false
            publish("friend-initial-items.out",value)
        end
    end
    local smooth=seat and scripts and dofile(scripts.."/SmoothPose.lua")()
    local contents=seat and dofile(scripts.."/ItemContents.lua")
    local items,releaseItems,renderCargo,lookupHeld
    local system=StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
    local gameplay=StaticFindObject("/Script/Engine.Default__GameplayStatics")
    local function playing() return (arranged or hosting) and not disconnected end
    if seat then _G.HydroActorRevision=dofile(scripts.."/ActorChanges.lua")(playing,gameEvents) end
    local f3={KeyName=FName("F3")}
    local f3Down=false
    local perf=seat and dofile(scripts.."/SessionPerformance.lua")(mailbox,gameplay,system)
    local nextProbe=0
    local guestTimerPaused=false
    local function guestAutosave(c)
        if seat=="B" and system:K2_IsTimerActive(c,"Autosave") then
            -- StartAutosaverTimer can also re-arm this delegate after a settings change.
            system:K2_PauseTimer(c,"Autosave")
            guestTimerPaused=true
        end
    end
    local avatar,remoteActor,removeAvatar,party
    if hosting then
        peers=dofile(scripts.."/HostPeers.lua")(mailbox,diskTake,publish)
        function peers.pose(id)
            if id=="2" then return remoteActor and remoteActor() end
            return party and party.actor(id)
        end
        function peers.location(id)
            local a=peers.pose(id)
            if a and a:IsValid() then return a:K2_GetActorLocation() end
        end
        _G.HydroPeers=peers
        publish("multi.ready","1")
    end
    local sessionMenu
    local makeVehicle=seat and dofile(scripts.."/StarterTruck.lua")
    local truck=seat and makeVehicle(seat,take,publish,playing)
    local fleet=seat and dofile(scripts.."/FleetVehicles.lua")(seat,take,publish,playing,makeVehicle,
        dofile(scripts.."/VehicleCatalog.lua"),truck.chassis)
    local function riding(id) return truck.riding(id) or fleet.riding(id) end
    local function forgetVehicleRider(actor)
        truck.forget(actor)
        fleet.forget(actor)
    end
    local market=seat and dofile(scripts.."/Market.lua").start
    -- Game Blueprint functions are loaded with the play world.
    local marketTick
    local dialogue
    if seat then
        items,releaseItems,renderCargo,lookupHeld=dofile(scripts.."/LooseItems.lua")(seat,mailbox,take,publish,contents,playing,gameEvents,truck.chassis)
        party=dofile(scripts.."/PartyAvatars.lua")(seat,take,scripts,contents,riding,forgetVehicleRider)
        avatar,remoteActor,removeAvatar=dofile(scripts.."/CoopAvatar.lua")(seat,take,publish,function(...)
            if not riding() then smooth.push(...) end
        end,contents,gameEvents)
    end
    local terrain=seat and dofile(scripts.."/WorldEdits.lua")(seat,take,publish)
    local function disconnect(reason,releaseWorld)
        if disconnected or (not arranged and not friendWorldLoaded) then return end
        disconnected,arranged=true,false
        gameEvents.clear()
        if _G.HydroResetActorTracking then _G.HydroResetActorTracking() end
        local timer,c=driver,sessionController
        driverAddress,driver,heartbeat,sessionController=nil,nil,nil,nil
        resumePolling=os.time()+3
        if _G.HydroFrameProfile then _G.HydroFrameProfile.run=nil end
        if _G.HydroBedTrace then _G.HydroBedTrace.id=nil end
        publish("disconnected.txt",reason)
        -- Only release actors at confirmation or in the surviving world.
        -- The map-change fallback may already be running in another world.
        if releaseWorld and c and c:IsValid() and c:GetWorld():GetAddress()==sessionWorld then
            if sessionMenu then sessionMenu.release(c,reason=="peer left") end
            if reason=="peer left" and guestTimerPaused and system:K2_IsTimerPaused(c,"Autosave") then
                system:K2_UnPauseTimer(c,"Autosave")
            end
            if timer and timer:IsValid() then
                StaticFindObject("/Script/Engine.Default__KismetSystemLibrary"):K2_ClearTimer(timer,"ForceNetUpdate")
            end
            truck.release(remoteActor())
            fleet.release()
            if dialogue and dialogue.release then dialogue.release() end
            removeAvatar()
            party.release()
            releaseItems(c)
        end
    end
    if seat then
        -- The menu is another load of L_GameWorld. Its name cannot identify
        -- the lifetime of a controller, a truck or a voxel-world pointer.
        RegisterHook("/Script/Engine.GameplayStatics:OpenLevel",function()
            disconnect("open level")
        end)
        gameEvents.onLeaveGame(function() disconnect("leave game",true) end)
    end
    local slot=os.getenv("HYDRONEER_LOAD_SAVE")
    local creative=os.getenv("HYDRONEER_NEW_CREATIVE")
    local expectCreative=creative or os.getenv("HYDRONEER_LOAD_CREATIVE")
    slot=slot or creative
    local advanceLoad=slot and dofile(scripts.."/SavedWorld.lua")(slot,creative,expectCreative,publish)
    local function update()
        if disconnected and os.time()<resumePolling then return end
        local tickStart=os.clock()
        local c
        if playing() and driver and driver:IsValid() then c=gameplay:GetPlayerController(driver,0)
        else c=FindFirstOf("PlayerController") end
        if not c or not c:IsValid() then return end
        if take("close.request") then
            disconnect("quit",true)
            StaticFindObject("/Script/Engine.Default__KismetSystemLibrary"):QuitGame(c,c,0,false)
            return
        end
        local down=not friendWorldLoaded and c:IsInputKeyDown(f3)
        if down and not f3Down then showPositions() end
        f3Down=down
        if not seat then return end
        if hosting and not sessionWorld then sessionWorld,sessionController=c:GetWorld():GetAddress(),c end
        if playing() and c:GetWorld():GetAddress()~=sessionWorld then disconnect("world changed") end
        if disconnected then
            local menu=not menuSeen and FindFirstOf("UI_MainMenu_C")
            if menu and menu:IsValid() and menu:IsInViewport() then
                menuSeen=true
                publish("menu-status.txt","main menu")
            end
            return
        end
        if peers then
            local hadPrimary=peers.has("2")
            peers.refresh()
            if hadPrimary and not peers.has("2") then forgetVehicleRider(remoteActor()); removeAvatar() end
        end
        if take("peer-left") then
            disconnect("peer left",true)
            return
        end
        if slot and advanceLoad(c) then slot=nil end
        if not slot then perf.sample(c,playing() and "connected" or "loaded") end
        local time=os.clock()
        local probe=time>=nextProbe
        if probe then nextProbe=time+0.25 end
        local pawn = c.Pawn
        if not pawn:IsValid() then return end
        if not slot and not arranged then
            local ticket=take("baseline-frames.request")
            if ticket and #ticket==32 and ticket:match("^%x+$") then
                dofile(scripts.."/FrameProfile.lua")("baseline",ticket,c,publish)
            end
        end
        if probe and take("coop-probe.request") then
            local gameplay=StaticFindObject("/Script/Engine.Default__GameplayStatics")
            if not gameplay:GetPlayerController(c,1):IsValid() then gameplay:CreatePlayer(c,-1,true) end
        end
        if probe and take("avatar-probe.request") then
            local rows={}
            for _,pc in ipairs(FindAllOf("PlayerController") or {}) do
                if pc:IsValid() and pc.Pawn:IsValid() then
                    local m=pc.Pawn.Mesh
                    table.insert(rows,pc:GetFullName().." / "..pc.Pawn:GetFullName().." anim="..tostring(m.AnimClass:GetFullName()))
                    for _,owner in ipairs({pc.Pawn,pc,StaticFindObject("/Script/Engine.Default__GameplayStatics"):GetGameInstance(c)}) do
                        owner:GetClass():ForEachFunction(function(fn) table.insert(rows,fn:GetFName():ToString()) end)
                        owner:GetClass():ForEachProperty(function(prop) table.insert(rows,"property "..prop:GetFName():ToString()) end)
                    end
                end
            end
            for _,kind in ipairs({"AnimSequence","SkeletalMeshComponent"}) do
                for _,obj in ipairs(FindAllOf(kind) or {}) do
                    if obj:IsValid() then table.insert(rows,obj:GetFullName()..(kind=="SkeletalMeshComponent" and (" = "..tostring(obj.SkeletalMesh:GetFullName())) or "")) end
                end
            end
            publish("avatar-probe.txt",table.concat(rows,"\n"))
        end

        if probe and take("item-probe.request") then
            local rows={}
            for _,item in ipairs(FindAllOf("BP_ShovelT1_C") or {}) do
                if item:IsValid() then
                    local p=item:K2_GetActorLocation()
                    table.insert(rows,string.format("%s %.1f %.1f %.1f root=%s",item:GetFullName(),p.X,p.Y,p.Z,item.RootComponent:GetFullName()))
                    local cl=item:GetClass()
                    while cl:IsValid() do
                        table.insert(rows,cl:GetFName():ToString())
                        cl=cl:GetSuperStruct()
                    end
                end
            end
            local base=FindFirstOf("BP_ParentItem_C")
            if base and base:IsValid() then
                local cl=base:GetClass()
                while cl:IsValid() and cl:GetFName():ToString()~="BP_ParentItem_C" do cl=cl:GetSuperStruct() end
                cl:ForEachProperty(function(pr) table.insert(rows,pr:GetFName():ToString()) end)
            end
            for _,item in ipairs(FindAllOf("BP_ParentItem_C") or {}) do
                local n=item:GetFullName()
                if n and n:match("_C_%d+$") then table.insert(rows,n) end
            end
            publish("item-probe.txt",table.concat(rows,"\n"))
        end
        local action=probe and take("menu.request")
        if action then
            if action=="leave" then
                if not c.OpenUI:IsValid() then
                    c:InpActEvt_EscMenu_K2Node_InputActionEvent_4({KeyName=FName("Escape")})
                end
                local esc=c.OpenUI
                if esc:IsValid() and esc:GetClass():GetFName():ToString()=="UI_EscMenu_C" then
                    esc:BndEvt__MainMenuConfirmButton_K2Node_ComponentBoundEvent_6_OnButtonClickedEvent__DelegateSignature()
                    return
                end
            end
            local menu=FindFirstOf("UI_MainMenu_C")
            local buttons={
                continue="BndEvt__UI_MainMenu_ContinueButton_1_K2Node_ComponentBoundEvent_14_OnButtonClickedEvent__DelegateSignature",
                new="BndEvt__NewGameButton_K2Node_ComponentBoundEvent_0_OnButtonClickedEvent__DelegateSignature",
                confirm="BndEvt__UI_MainMenu_NewGameConfirmButton_K2Node_ComponentBoundEvent_10_OnButtonClickedEvent__DelegateSignature",
                play="BndEvt__UI_MainMenu_ButtonNewGameConfirm_K2Node_ComponentBoundEvent_23_OnButtonClickedEvent__DelegateSignature"
            }
            if action=="name" then
                for _,box in ipairs(FindAllOf("EditableTextBox") or {}) do
                    if box:IsValid() then box:SetText(FText("Multiplayer"..seat)) end
                end
            elseif menu and menu:IsValid() and buttons[action] then menu[buttons[action]](menu) end
        end
        if probe and take("inspect.request") then
            local rows = {}
            for _, o in ipairs(FindAllOf("UserWidget") or {}) do
                if o:IsValid() and o:IsInViewport() then
                    table.insert(rows,o:GetFullName())
                    o:GetClass():ForEachFunction(function(fn) table.insert(rows, fn:GetFName():ToString()) end)
                end
            end
            for _,comp in ipairs(FindAllOf("SkeletalMeshComponent") or {}) do
                if comp:IsValid() and comp:GetOwner():IsValid() and comp:GetOwner():GetAddress()==pawn:GetAddress() then
                table.insert(rows,comp:GetFullName().." = "..tostring(comp.SkeletalMesh:GetFullName()))
                end
            end
            for _,mesh in ipairs(FindAllOf("SkeletalMesh") or {}) do table.insert(rows,mesh:GetFullName()) end
            publish("inspect.txt",table.concat(rows,"\n"))
        end
        if not arranged and not slot and take("arrange.request") then
            local p = pawn:K2_GetActorLocation()
            local dir = seat == "A" and 1 or -1
            pawn:K2_SetActorLocation({X=p.X+dir*130,Y=p.Y,Z=p.Z},false,{},true)
            c:SetControlRotation({Pitch=0,Yaw=dir==1 and 180 or 0,Roll=0})
            arranged = true
            sessionWorld=c:GetWorld():GetAddress()
            sessionController=c
        end
        if not playing() or slot then return end
        local started=perf.mark("setup",tickStart)
        if not sessionMenu then sessionMenu=dofile(scripts.."/SessionMenu.lua")(playing,take,publish,mailbox,seat=="A") end
        sessionMenu.tick(c)
        guestAutosave(c)
        pawn=c["Game Character"]
        if not pawn:IsValid() then return end
        local check=take("check.request")
        if check then
            local ticket,op=check:match("^pause (%x+) (%a+)$")
            if ticket and #ticket==32 then sessionMenu.check(op,ticket,c,publish)
            else dofile(scripts.."/PlayChecks.lua")(check,c,pawn,publish) end
        end
        started=perf.mark("menu",started)
        truck.tick(c,pawn)
        fleet.tick(c,pawn)
        started=perf.mark("truck",started)
        if not marketTick then marketTick=market(seat,take,publish,playing) end
        marketTick(c)
        started=perf.mark("market",started)
        if not dialogue then dialogue=dofile(scripts.."/NpcDialogue.lua")(c,seat,take,publish) end
        local dialogueOK,dialogueError=pcall(dialogue.tick,c)
        if not dialogueOK then publish("dialogue-error.txt",tostring(dialogueError)) end
        started=perf.mark("dialogue",started)
        if dialogue.move then dialogue.move(c) end
        started=perf.mark("npc",started)
        local rec=items(c,pawn,seat=="A" and remoteActor() or nil)
        started=perf.mark("items",started)
        local p=pawn:K2_GetActorLocation()
        serial=serial+1
        local velocity=pawn:GetVelocity()
        if arranged then
            publish("pose.txt",string.format("%d %.2f %.2f %.2f %.2f %s %s %.2f %.2f %.2f",serial,p.X,p.Y,p.Z,pawn:K2_GetActorRotation().Yaw,seat,motion(pawn),velocity.X,velocity.Y,velocity.Z))
        end
        local msg=take("peer.pose")
        local pose
        if msg then
            local seq,x,y,z,yaw,peer,state,vx,vy,vz=msg:match("^(%d+) ([-%d.]+) ([-%d.]+) ([-%d.]+) ([-%d.]+) ([AB]) (%a+) ([-%d.]+) ([-%d.]+) ([-%d.]+)$")
            if seq and clips[state] then pose={seq=seq,loc={X=tonumber(x),Y=tonumber(y),Z=tonumber(z)},yaw=tonumber(yaw),seat=peer,state=state,velocity={X=tonumber(vx),Y=tonumber(vy),Z=tonumber(vz)}} end
        end
        started=perf.mark("pose",started)
        local function trace(err) return debug.traceback(tostring(err),2) end
        local ok,why=xpcall(terrain,trace,c,pawn)
        if not ok then publish("terrain-error.txt",tostring(why)) end
        started=perf.mark("terrain",started)
        avatar(c,pawn,rec,pose)
        party.tick(c,pawn,lookupHeld)
        truck.present(remoteActor(),party.actor)
        fleet.present(remoteActor(),party.actor)
        perf.mark("avatar",started)
        perf.finishTick(tickStart)
    end
    local nextUpdate,lastRender,walkUntil=0,-1,0
    local function report(err)
        if tostring(err)~=lastError then
            lastError=tostring(err)
            publish("live-error.txt",lastError)
            log(lastError)
        end
    end
    local function frame()
        heartbeat=os.time()
        local now=gameplay:GetRealTimeSeconds(driver)
        if now-lastRender<0.008 and now>=lastRender then return end
        lastRender=now
        if _G.HydroAdvanceActorFrame then _G.HydroAdvanceActorFrame() end
        local frameStart=perf.beginFrame()
        local started=os.clock()
        if dialogue and dialogue.render then dialogue.render(now) end
        started=perf.mark("npc",started)
        truck.render()
        fleet.render()
        if renderCargo then renderCargo(now) end
        if not riding() then smooth.render() end
        if party then party.render() end
        if walkUntil>now and not sessionMenu.blocked() then
            local c=gameplay:GetPlayerController(driver,0)
            if c.Pawn:IsValid() then c.Pawn:AddMovementInput(c.Pawn:GetActorForwardVector(),1.0,true) end
        end
        perf.mark("presentation",started)
        if now<nextUpdate then perf.endFrame(frameStart,now,driver); return end
        nextUpdate=now+0.055
        if take("walk.request") then walkUntil=now+3 end
        update()
        if playing() then perf.endFrame(frameStart,now,driver) end
    end
    local hooked=false
    local function startDriver(c)
        if not hooked then
            RegisterHook("/Script/Engine.Actor:ForceNetUpdate",function(ctx)
                if not playing() or not driverAddress or ctx:get():GetAddress()~=driverAddress then return end
                local ok,err=xpcall(frame,function(e) return debug.traceback(tostring(e),2) end)
                if not ok then report(err) end
            end)
            hooked=true
        end
        driver=c:GetWorld():SpawnActor(StaticFindObject("/Script/Engine.Actor"),{X=0,Y=0,Z=0},{Pitch=0,Yaw=0,Roll=0})
        driverAddress=driver:GetAddress()
        driver:SetActorEnableCollision(false)
        driver:SetActorHiddenInGame(true)
        lastRender,nextUpdate=-1,0
        system:K2_SetTimer(driver,"ForceNetUpdate",0.016,true,0,0)
    end
    -- Only the root mod dispatcher may enqueue game-thread bootstrap work.
    return function()
        local ok,err=pcall(function()
            update()
            if playing() and (not driver or not driver:IsValid()) then
                local c=FindFirstOf("PlayerController")
                if c and c:IsValid() and c.Pawn:IsValid() then startDriver(c) end
            end
        end)
        if not ok then report(err) end
    end,function() return not heartbeat or os.time()-heartbeat>=2 end
end

local playSeat=os.getenv("HYDRONEER_PLAY_SEAT")
local playTick,needsPlay,menuTick,needsMenu
if mailbox and playSeat then
    playTick,needsPlay=startPlaySession(mailbox,playSeat,scripts)
elseif scripts then
    menuTick,needsMenu=dofile(scripts.."/FriendMenu.lua")(scripts,mailbox,function(folder,seat)
        playTick,needsPlay=startPlaySession(folder,seat,scripts,true)
    end,log)
end

local ready=false
RegisterInitGameStatePostHook(function() ready=true end)
local pending=false
LoopAsync(300,function()
    if not ready or pending then return false end
    local closePath=not playTick and mailbox and (mailbox.."/close.request")
    local close=closePath and io.open(closePath,"r")
    if close then close:close() end
    if not close and not (needsPlay and needsPlay()) and not (needsMenu and needsMenu()) then return false end
    pending=true
    ExecuteInGameThread(function()
        local ok,err=xpcall(function()
            if close then
                local c=FindFirstOf("PlayerController")
                if c and c:IsValid() then
                    os.remove(closePath)
                    StaticFindObject("/Script/Engine.Default__KismetSystemLibrary"):QuitGame(c,c,0,false)
                    return
                end
            end
            if needsMenu and needsMenu() then menuTick() end
            if needsPlay and needsPlay() then playTick() end
        end,debug.traceback)
        if not ok then log(tostring(err)) end
        pending=false
    end)
    return false
end)
