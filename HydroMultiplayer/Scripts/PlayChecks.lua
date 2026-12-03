-- One-shot engine diagnostics for isolated playtest sessions.
return function(check,c,pawn,publish)
    local ticket,op=check:match("^controls (%x+) ([%w%-]+)$")
    if ticket and #ticket==32 then
        local ok,value=pcall(dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/ControlChecks.lua"),op,c,pawn)
        publish("controls-"..ticket..".txt",(ok and "" or "error ")..tostring(value))
        return
    end
    local farm=check:match("^farmbench ([%w,%-]+)$")
    if farm then
        local ok,result=pcall(dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/FarmChecks.lua"),c,farm)
        publish("farmbench.txt",tostring(result))
        return
    end
    local craftTicket,mode=check:match("^craftupgrade (%x+) (%a+)$")
    if craftTicket and #craftTicket==32 and (mode=="inspect" or mode=="apply" or mode=="status" or mode=="audit") then
        local ok,result=pcall(dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/CraftSessionUpgrade.lua"),c,publish,mode)
        publish("craftupgrade-"..craftTicket..".txt",ok and result or ("error "..tostring(result)))
        return
    end
    if check=="save-world" then
        if c.SaveEnabled then c["EMS Save"](c) end
        return
    end
    if check=="autosave-status" or check=="autosave-short" or check=="autosave-restore" then
        local sys=StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
        if check=="autosave-short" then c:StartAutosaverTimer(8)
        elseif check=="autosave-restore" then c:StartAutosaverTimer(sys:GetConsoleVariableFloatValue("r.Autosave")) end
        publish("autosave-status.txt",string.format("active=%s paused=%s remaining=%.2f",
            tostring(sys:K2_IsTimerActive(c,"Autosave")),tostring(sys:K2_IsTimerPaused(c,"Autosave")),
            sys:K2_GetTimerRemainingTime(c,"Autosave")))
        return
    end
    local terrainTicket,terrainOp=check:match("^vehicleterrain (%x+) (%a+)$")
    if terrainTicket and #terrainTicket==32 and
        (os.getenv("HYDRONEER_PLAY_SEAT") or os.getenv("HYDRONEER_MENU_TEST")=="1") then
        local ok,result=xpcall(dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/VehicleTerrainChecks.lua"),
            function(err) return debug.traceback(tostring(err),2) end,terrainOp,c,pawn,terrainTicket)
        publish("vehicleterrain-"..terrainTicket..".txt",(ok and "" or "error ")..tostring(result))
        return
    end
    local itemTicket,itemOp=check:match("^item (%x+) ([%a]+)$")
    if itemTicket and #itemTicket==32 then
        local ok,value=xpcall(dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/ItemInteractionChecks.lua"),
            function(err) return debug.traceback(tostring(err),2) end,itemOp,c)
        publish("item-"..itemTicket..".txt",(ok and "" or "error ")..tostring(value))
        return
    end
    local machineTicket,machineOp=check:match("^machine (%x+) (%a+)$")
    if machineTicket and #machineTicket==32 then
        return dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/MachineChecks.lua")(machineOp,machineTicket,c,publish)
    end
    if check=="creative" or check=="creative-copy" then
        local world=c:GetWorld():GetAddress()
        local function instances(class)
            local list={}
            for _,a in ipairs(FindAllOf(class) or {}) do
                if a:IsValid() and a:GetWorld():IsValid() and a:GetWorld():GetAddress()==world and a.SpawnType~=2 then
                    list[#list+1]=a
                end
            end
            return list
        end
        local wands=instances("BP_CreativeWand_C")
        local tools=instances("BP_ShovelT1_C")
        local before=#tools
        if check=="creative-copy" and c["IsCreativeMode?"] and wands[1] and tools[1] then
            wands[1]:LMBDown(tools[1])
        end
        publish("creative-check.txt",string.format("creative=%s wands=%d shovels=%d after=%d",
            tostring(c["IsCreativeMode?"]),#wands,before,#instances("BP_ShovelT1_C")))
        return
    end
    local poseTicket,poseCheck=check:match("^npcpose (%x+) ([%w _%-]+)$")
    if poseTicket and #poseTicket==32 then
        local ok,result=pcall(dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/DialogueChecks.lua"),poseCheck,c,publish)
        publish("npcpose-"..poseTicket..".txt",ok and result or ("ERROR "..tostring(result)))
        return
    end
    local npcCommand=check:match("^npc ([%w _%-]+)$")
    if npcCommand then
        local ok,result=pcall(dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/DialogueChecks.lua"),npcCommand,c,publish)
        publish("npc-check.txt",ok and result or tostring(result))
        return
    end
    local positionsTicket=check:match("^npcpositions (%x+)$")
    if positionsTicket and #positionsTicket==32 then
        publish("npcpositions-"..positionsTicket..".txt",assert(_G.HydroDialogue).positions())
        return
    end
    local inspectTicket,subject=check:match("^coop (%x+) (%a+)$")
    if inspectTicket and #inspectTicket==32 and (subject=="seat" or subject=="market" or subject=="dialogue") then
        local script=subject=="dialogue" and "/DialogueChecks.lua" or "/TruckChecks.lua"
        local command=subject=="dialogue" and "status" or subject
        local ok,result=pcall(dofile(os.getenv("HYDRONEER_MOD_SCRIPTS")..script),command,c)
        local value=tostring(result):gsub("\\","\\\\"):gsub('"','\\"'):gsub("\r","\\r"):gsub("\n","\\n")
        publish("coop-"..inspectTicket..".json",'{"'..(ok and 'report' or 'error')..'":"'..value..'"}')
        return
    end
    local vehicleTicket,vehicleOp=check:match("^vehicle (%x+) ([%w_ ]+)$")
    if vehicleTicket and #vehicleTicket==32 and
        (os.getenv("HYDRONEER_PLAY_SEAT") or os.getenv("HYDRONEER_MENU_TEST")=="1") then
        local ok,result=pcall(dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/VehicleSyncChecks.lua"),vehicleOp,c)
        publish("vehicle-"..vehicleTicket..".txt",(ok and "" or "error ")..tostring(result))
        return
    end
    local driveOp=check:match("^truck ([%a%-]+)$")
    if driveOp then
        local ok,result=pcall(dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/TruckChecks.lua"),driveOp,c)
        publish("truck-check.txt",ok and result or tostring(result))
        return
    end
    local frameTicket,mode=check:match("^frames (%x+) (%a+)$")
    if frameTicket and #frameTicket==32 and (mode=="current" or mode=="upgrade") then
        local ok,msg=pcall(dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/FrameProfile.lua"),mode,frameTicket,c,publish)
        if not ok then publish("frames-"..frameTicket..".json",'{"error":"Frame profiler setup failed"}'); publish("frame-error.txt",tostring(msg)) end
        return
    end
    local ticket,command=check:match("^mine (%x+) (%a+)$")
    if ticket and #ticket==32 then
        return dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/MineHarness.lua")(command,ticket,c,publish)
    end
    local rows={}
    local function test(label,fn)
        local ok,res=pcall(fn)
        rows[#rows+1]=label.." "..(ok and "ok " or "error ")..tostring(res)
        publish("check.txt",table.concat(rows,"\n"))
        if ok then return res end
    end
    if check=="loot" then
        for _,r in ipairs(FindAllOf("BP_ParentRawResource_C") or {}) do
            if r:IsValid() and r.SpawnType~=2 and r:GetFullName():match("_C_%d+$") then
                test("resource",function() return r:GetClass():GetFName():ToString().." "..r.Weight.." "..tostring(r.BeingStoredBy:GetFullName()) end)
            end
        end
        publish("check.txt",table.concat(rows,"\n"))
    elseif check=="gait" then
        for _,other in ipairs(FindAllOf("BP_Character_HydroGuy_C") or {}) do
            if other:IsValid() and not other.Controller:IsValid() and other:GetClass():GetFName():ToString()=="BP_Character_HydroGuy_C" then
                test("stride",function()
                    local mesh=other.Mesh
                    local left=mesh:GetSocketTransform(FName("foot_l"),2).Translation
                    local right=mesh:GetSocketTransform(FName("foot_r"),2).Translation
                    local anim=mesh:GetAnimInstance()
                    return string.format("speed %.1f mode %d feet %.2f %.2f %.2f / %.2f %.2f %.2f pelvis %.2f",
                        anim.Speed,anim.MovementMode,left.X,left.Y,left.Z,right.X,right.Y,right.Z,anim.PelvisIK_Offset)
                end)
            end
        end
    elseif check=="soil-pan" or check=="soil-bucket" or check=="scrub" or check=="water-pan" or check=="tool-pan" or check=="tool-bucket" then
        local kind=check:match("bucket$") and "BP_Bucket_C" or "BP_Pan_C"
        for _,target in ipairs(FindAllOf(kind) or {}) do
            if target:IsValid() and target.SpawnType~=2 and target:GetFullName():match("_C_%d+$") then
                test(check,function()
                    if check=="scrub" then target:Scrubbed()
                    elseif check=="water-pan" then target:InLiquid(true,target.RootComponent,1)
                    elseif check:match("^tool") then
                        local result={}
                        c.CarryingItem:HitActorItem(c,target,result)
                        return result["Success?"]
                    else target:AddDirt(5,1,0) end
                end)
                break
            end
        end
    elseif check=="terrain" or check=="sample" or check=="bench" or check=="aim" or check=="dig" or check=="add" or check=="use" then
        local ws=FindAllOf("BP_HydroVoxelWorld_C") or {}
        local w,dist
        local p=pawn:K2_GetActorLocation()
        for _,o in ipairs(ws) do
            if o:IsCreated() then
                local x=o:K2_GetActorLocation()
                local d=(x.X-p.X)^2+(x.Y-p.Y)^2
                if not dist or d<dist then w,dist=o,d end
            end
        end
        if not test("plot",function() return w:GetFullName() end) then return end
        local data=StaticFindObject("/Script/Voxel.Default__VoxelDataTools")
        test("data",function() return data:GetFullName() end)
        test("size",function() return w.VoxelSize end)
        local q={X=0,Y=0,Z=0}
        local pt=test("global",function() return w:K2_LocalToGlobal(q) end)
        test("top",function() return w.TOPSOIL:K2_GetComponentLocation().Z end)
        test("pos",function() return string.format("%.1f %.1f %.1f",pt.X,pt.Y,pt.Z) end)
        local cubic=StaticFindObject("/Script/Voxel.Default__VoxelCubicLibrary")
        local function column()
            local bits={}
            for z=-8,8 do bits[#bits+1]=cubic:GetCubicVoxelValue(w,{X=0,Y=0,Z=z}) and "1" or "0" end
            return table.concat(bits)
        end
        test("column",column)
        if check=="sample" or check=="bench" then
            test("exact",function()
                local folder=os.getenv("HYDRONEER_DIAGNOSTICS_DIR")
                local path=folder.."/voxel.values"
                os.remove(path)
                local f=assert(io.open(folder.."/voxel.query","w"))
                f:write(w:GetFName():ToString()," 0 0 0 ",check=="bench" and 6 or 3); f:close()
                local fn=assert(package.loadlib(os.getenv("HYDRONEER_MOD_SCRIPTS").."/VoxelPatchBatch.dll","sample_plot"))
                local function run(reader)
                    local t=os.clock(); reader(); local ms=(os.clock()-t)*1000
                    f=assert(io.open(path,"rb")); local raw=f:read("*a"); f:close()
                    return raw,ms
                end
                local raw,ms=run(fn)
                if check=="bench" then
                    local legacy=package.loadlib(os.getenv("HYDRONEER_MOD_SCRIPTS").."/VoxelSamples.dll","sample_plot")
                    if legacy then
                        os.remove(path)
                        local other,legacyMs=run(legacy)
                        return string.format("batch %.1f ms, scalar %.1f ms, identical %s (%d samples)",ms,legacyMs,tostring(other==raw),#raw//4)
                    end
                end
                return #raw.." bytes, first "..string.unpack("<f",raw)
            end)
        end
        if check=="aim" then
            test("aim",function()
                pawn:K2_TeleportTo({X=pt.X,Y=pt.Y,Z=w.TOPSOIL:K2_GetComponentLocation().Z+150},{Pitch=0,Yaw=0,Roll=0})
                c:SetControlRotation({Pitch=-89,Yaw=0,Roll=0})
            end)
        elseif check=="dig" or check=="add" then
            test("edit",function() c:MoveDirt(check=="dig",40) end)
        elseif check=="use" then
            test("use",function()
                local hit=c.CrosshairTraceHit
                local p=hit.ImpactPoint
                c.CarryingItem:LMBDownWhileCarrying(c,hit.Actor:Get(),{X=p.X,Y=p.Y,Z=p.Z},{})
            end)
        end
        test("impact",function() local p=c.CrosshairTraceHit.ImpactPoint; return string.format("%.1f %.1f %.1f",p.X,p.Y,p.Z) end)
        test("world",function() return c.VoxelWorld:GetFullName() end)
        test("hit",function() return c.LastThingLookingAt:GetFullName() end)
    end
end
