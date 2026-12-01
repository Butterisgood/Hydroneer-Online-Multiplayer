local function valid(o) return o and o:IsValid() end
local function where(p) return string.format("%.1f,%.1f,%.1f",p.X,p.Y,p.Z) end
local function asset(o) return valid(o) and o:GetFullName() or "-" end
return function(cmd,c,publish)
    local char=c["Game Character"]
    local rows,npcs={},{}
    local pos=char:K2_GetActorLocation()
    if cmd=="status" then
        local s=assert(_G.HydroDialogue).stats
        return string.format("local=%d remote=%d route=%s playingAtStart=%s subtitleVisibilityAtStart=%s\nspeaker=%s\nnpc=%s\nwave=%s\ncaption=%s",
            s.localCount,s.remoteCount,tostring(s.lastKind),tostring(s.playing),tostring(s.visibility),
            tostring(s.speaker),tostring(s.id),tostring(s.path),tostring(s.text))
    end
    if cmd=="mark" then
        assert(valid(char.Controller),"This check requires an on-foot player")
        local r=c:GetControlRotation()
        _G.HydroDialogueMark={p={X=pos.X,Y=pos.Y,Z=pos.Z},r={Pitch=r.Pitch,Yaw=r.Yaw,Roll=r.Roll},
            subtitles=c.HUD.SizeBox_Subtitles:GetVisibility()}
        return "marked "..where(pos)
    elseif cmd=="restore" then
        local m=assert(_G.HydroDialogueMark)
        char:K2_SetActorLocation(m.p,false,{},true)
        c:SetControlRotation(m.r)
        c.HUD.SizeBox_Subtitles:SetVisibility(m.subtitles)
        _G.HydroDialogueMark=nil
        return "restored "..where(char:K2_GetActorLocation())
    elseif cmd=="subs on" or cmd=="subs off" then
        assert(_G.HydroDialogueMark)
        c.HUD:Callback_EnableSubtitles(cmd=="subs on")
        return "subtitle visibility="..c.HUD.SizeBox_Subtitles:GetVisibility()
    end
    local op,id=cmd:match("^(%a+) ([%w_%-]+)$")
    if cmd=="poses" or op=="sit" or op=="unsit" or op=="near" then
        local api=assert(_G.HydroDialogue)
        local actors=api.actors()
        if cmd=="poses" then
            for key,r in pairs(actors) do
                if valid(r.npc) then
                    local p=r.npc:K2_GetActorLocation()
                    local distance=math.sqrt((p.X-pos.X)^2+(p.Y-pos.Y)^2+(p.Z-pos.Z)^2)
                    local name=r.npc.Name:ToString():gsub("[%c%s=]","_")
                    npcs[#npcs+1]={d=distance,row=string.format("id=%s %s distance=%.0f name=%s",
                        key,api.poseTools.describe(r.npc),distance,name)}
                end
            end
            table.sort(npcs,function(a,b) return a.d<b.d end)
            for _,r in ipairs(npcs) do rows[#rows+1]=r.row end
            return table.concat(rows,"\n")
        end
        local n=actors[id] and actors[id].npc
        assert(valid(n),"NPC not loaded")
        if op=="near" then
            assert(_G.HydroDialogueMark and valid(char.Controller),"Mark an on-foot player first")
            local p=n:K2_GetActorLocation()
            -- The front of a patrol node may face the fence or wall it's attached to.
            for _,offset in ipairs({0,90,-90,180,45,-45,135,-135}) do
                local angle=n:K2_GetActorRotation().Yaw+offset
                local rotation={Pitch=0,Yaw=angle+180,Roll=0}
                local rad=math.rad(angle)
                if char:K2_TeleportTo({X=p.X+math.cos(rad)*250,Y=p.Y+math.sin(rad)*250,Z=p.Z+10},rotation) then
                    c:SetControlRotation(rotation)
                    return "near "..id
                end
            end
            error("Could not find a standing spot next to "..id)
        end
        assert(api.seat=="A","The host owns NPC poses")
        if op=="sit" then
            assert(not api.poseFixture,"Restore the previous NPC pose first")
            api.poseFixture={id=id,address=n:GetAddress(),prior=api.poseTools.sit(n)}
        else
            local prior=assert(api.poseFixture,"No NPC pose fixture")
            assert(prior.id==id and prior.address==n:GetAddress(),"NPC pose fixture changed")
            api.poseTools.unsit(n,prior.prior)
            api.poseFixture=nil
        end
        return "id="..id.." "..api.poseTools.describe(n)
    end
    for _,n in ipairs(FindAllOf("BP_NPC_C") or {}) do
        if valid(n) and n:GetFullName():find(":PersistentLevel.",1,true) then
            local p=n:K2_GetActorLocation()
            npcs[#npcs+1]={npc=n,d=(p.X-pos.X)^2+(p.Y-pos.Y)^2+(p.Z-pos.Z)^2}
        end
    end
    table.sort(npcs,function(a,b) return a.d<b.d end)
    rows[1]="pawn="..asset(c.Pawn).." pos="..where(pos).." npcs="..#npcs
    local name=cmd:match("^approach ([%w_]+)$")
    if name then
        assert(_G.HydroDialogueMark and valid(char.Controller),"Mark an on-foot player first")
        for _,e in ipairs(npcs) do
            local n=e.npc
            if n:GetFName():ToString()=="BP_NPC_"..name then
                local q=n:K2_GetActorLocation()
                local f=n:GetActorForwardVector()
                char:K2_TeleportTo({X=q.X+f.X*115,Y=q.Y+f.Y*115,Z=q.Z+5},{Pitch=0,Yaw=n:K2_GetActorRotation().Yaw+180,Roll=0})
                return name.." overlap="..tostring(n.ProximityTrigger:IsOverlappingActor(char))
            end
        end
        error("NPC not loaded")
    end
    if cmd=="list" then
        for _,entry in ipairs(npcs) do
            local n=entry.npc
            rows[#rows+1]=string.format("%s | %s | %s | %s | radius %.0f | %s | %s",n["NPC ID"]:ToString(),n.Name:ToString(),
                n:GetFName():ToString(),where(n:K2_GetActorLocation()),n.ProximityTrigger:GetScaledSphereRadius(),asset(n.Voicelines_Idle),asset(n.LastVoiceLine))
        end
    end
    return table.concat(rows,"\n")
end
