-- Observe the NPC's existing voice component after the game has chosen its
-- line. A receiving listener has a separate component, so playback cannot echo.
local function valid(o) return o and o:IsValid() end
local function voicePath(path)
    if not path or #path>260 then return false end
    local file,asset=path:match("^/Game/Sounds/NPC/[%w_/]+/([%w_]+)%.([%w_]+)$")
    return file and file==asset
end
local identity={Translation={X=0,Y=0,Z=0},Rotation={X=0,Y=0,Z=0,W=1},Scale3D={X=1,Y=1,Z=1}}
return function(c,seat,take,publish)
    local game=StaticFindObject("/Script/Engine.Default__GameplayStatics")
    local audioClass=StaticFindObject("/Script/Engine.AudioComponent")
    local session=assert(os.getenv("HYDRONEER_DIAGNOSTICS_DIR"):match("(%x+)[/\\]?$"))
    local aiClass=StaticFindObject("/Script/AIModule.AIController")
    local poses=dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/NpcPoses.lua")(StaticFindObject,LoadAsset,aiClass,FName("TargetNode"))
    local movement=dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/NpcMovement.lua")(seat,session,take,publish,aiClass,poses)
    local actors,links={},{}
    local nextScan,nextPoll,serial,pulse=0,0,0,0
    local lastRevision,scanNotBefore
    local function forward(id,path,speaker,now,except)
        serial=serial+1
        for key,s in pairs(links) do
            if key~=except and now-s.seen<2 and #s.queue<12 then
                s.queue[#s.queue+1]={seq=serial,id=id,path=path,speaker=speaker,time=now}
                s.nextSend=0
            end
        end
    end
    local level,worldAddress,listener,controller="",nil,nil,c
    local lastByNpc={}
    local stats={localCount=0,remoteCount=0}
    local function record(kind,id,path,speaker,audio)
        stats.lastKind,stats.id,stats.path,stats.speaker=kind,id,path,speaker
        stats.playing=valid(audio) and audio:IsPlaying() or false
        stats.text=controller.HUD.TextBlock_Subtitles:GetText():ToString()
        stats.visibility=controller.HUD.SizeBox_Subtitles:GetVisibility()
        publish("dialogue-last.txt",string.format("%s %s %s\n%s\nlocal=%d remote=%d playing=%s visibility=%d\n%s",
            kind,id,speaker,path,stats.localCount,stats.remoteCount,tostring(stats.playing),stats.visibility,stats.text))
    end
    local function inWorld(n)
        if not valid(n) or not n:GetFullName():find(":PersistentLevel.",1,true) then return false end
        -- A streamed ULevel points to the live world even if n:GetWorld() names its package.
        local owner=n:GetOuter().OwningWorld
        return valid(owner) and owner:GetAddress()==worldAddress
    end
    local function identityOf(n)
        local id=n["NPC ID"]:ToString()
        if id=="None" then
            id=n:GetFName():ToString()
            if id:match("_C_%d+$") then
                -- Runtime object suffixes vary between processes. Unnamed
                -- spawns use their fixed spawn point, never their walking position.
                local p=n.SpawnTransform.Translation
                id=string.format("spawn_%s_%.0f_%.0f_%.0f",n.Name:ToString(),p.X,p.Y,p.Z):gsub("[^%w_]","_")
            end
        end
        if #id<=96 and id:match("^[%w_]+$") then return id end
    end
    local function scan()
        local current,ambiguous={},{}
        for _,n in ipairs(FindAllOf("BP_NPC_C") or {}) do
            if inWorld(n) then
                local id=identityOf(n)
                if id and current[id] then current[id],ambiguous[id]=nil,true
                elseif id and not ambiguous[id] then
                    local old=actors[id]
                    if old and old.address==n:GetAddress() then current[id]=old
                    else
                        local audio=n.Audio
                        local wave=valid(audio) and audio.Sound
                        current[id]={npc=n,address=n:GetAddress(),audio=audio,playing=valid(audio) and audio:IsPlaying(),wave=valid(wave) and wave:GetAddress()}
                    end
                end
            end
        end
        actors=current
    end
    local function observe(now)
        local char=controller["Game Character"]
        for id,r in pairs(actors) do
            if valid(r.npc) and valid(r.audio) then
                local playing=r.audio:IsPlaying()
                local wave=r.audio.Sound
                local addr=valid(wave) and wave:GetAddress()
                local started=addr and (addr~=r.wave or playing and not r.playing)
                r.playing,r.wave=playing,addr
                if started and valid(char) and r.npc.ProximityTrigger:IsOverlappingActor(char) then
                    local path=wave:GetFullName():match("^SoundWave (.+)$")
                    local speaker=r.npc.Name:ToString()
                    if voicePath(path) and #speaker<=128 and not speaker:find("[|%c]") then
                        lastByNpc[id]={time=now,path=path,origin=seat}
                        stats.localCount=stats.localCount+1
                        record("native",id,path,speaker,r.audio)
                        forward(id,path,speaker,now)
                    end
                end
            end
        end
    end
    local function hear(id,path,speaker,now)
        local entry=actors[id]
        local char=controller["Game Character"]
        if not entry or not valid(entry.npc) or not valid(char) then return false,true end
        local a,b=char:K2_GetActorLocation(),entry.npc:K2_GetActorLocation()
        if (a.X-b.X)^2+(a.Y-b.Y)^2+(a.Z-b.Z)^2>1200^2 then return false,true end
        local last=lastByNpc[id]
        -- Simultaneous independent overlaps can roll two clips on one NPC.
        -- The host's roll wins the tie and an identical native line plays once.
        if last and now-last.time<1.5 and last.origin==seat then
            if seat=="A" or last.path==path then return end
            local own=actors[id]
            if own and valid(own.audio) and own.audio:IsPlaying() then own.audio:Stop() end
        end
        local wave=StaticFindObject(path)
        if not valid(wave) then wave=LoadAsset(path) end
        if not valid(wave) or wave:GetClass():GetFName():ToString()~="SoundWave" then return end
        if not valid(listener) then
            listener=controller.PlayerCameraManager:AddComponentByClass(audioClass,false,identity,false)
            assert(valid(listener),"NPC listener unavailable")
            listener.bAllowSpatialization=false
            listener.bAutoDestroy=false
        end
        listener:SetSound(wave)
        listener:Play(0)
        local hud=controller.HUD
        hud["Display NPC Dialogue"](hud,FText(speaker),wave)
        lastByNpc[id]={time=now,path=path,origin=seat=="A" and "B" or "A"}
        stats.remoteCount=stats.remoteCount+1
        record("shared",id,path,speaker,listener)
        -- Match the native minimum idle cooldown on the matching NPC, including
        -- when both players approach it within a fraction of a second.
        local other=actors[id]
        if other and valid(other.npc) and valid(other.audio) and not other.audio:IsPlaying() then other.npc:IdleSoundCooldown(10) end
        return true
    end
    local function tick(pc)
        controller=pc
        local now=game:GetRealTimeSeconds(pc)
        if now<nextPoll and nextPoll-now<0.2 then return end
        nextPoll=now+0.09
        local w=pc:GetWorld()
        local address=w:GetAddress()
        if worldAddress~=address then
            actors,links,lastByNpc={}, {},{}
            level,worldAddress,nextScan,listener=w:GetFName():ToString(),address,0,nil
            lastRevision,scanNotBefore=nil,0
        end
        local revision=_G.HydroActorRevision and _G.HydroActorRevision("BP_NPC_C")
        if now>=nextScan or (revision~=lastRevision and now>=scanNotBefore) then
            scan()
            lastRevision,scanNotBefore=revision,now+0.35
            nextScan=now+(revision and 24 or 8)
        end
        observe(now)
        local peers=seat=="A" and _G.HydroPeers
        for key in pairs(links) do if peers and not peers.has(key) then links[key]=nil end end
        for _,key in ipairs(peers and peers.ids() or {"pair"}) do
            local s=links[key] or {queue={},received=0,seen=-10,nextSend=0}
            links[key]=s
            local queue=s.queue
            local wire
            if peers then wire=peers.take(key,"dialogue.in") else wire=take("dialogue.in") end
            if wire and #wire<=650 then
                local peer,world,ack,seq,id,speaker,path=wire:match("^D2|(%x+)|([%w_]+)|%d+|(%d+)|(%d+)|([%w_%-]+)|([^|]*)|([^|]*)$")
                if peer and #peer==32 and world==level and #id<=96 then
                    if s.session~=peer then
                        if s.session then queue={}; s.queue=queue end
                        s.session,s.received=peer,0
                    end
                    s.seen=now
                    if queue[1] and queue[1].seq==tonumber(ack) then table.remove(queue,1); s.nextSend=0 end
                    seq=tonumber(seq)
                    if seq>s.received and #speaker<=128 and not speaker:find("%c") and voicePath(path) then
                        local played,outOfRange=hear(id,path,speaker,now)
                        if peers and (played or outOfRange) then forward(id,path,speaker,now,key) end
                        s.received,s.nextSend=seq,0
                    end
                end
            end
            while queue[1] and now-queue[1].time>2.5 do table.remove(queue,1) end
            if now>=s.nextSend then
                local q=queue[1]
                pulse=pulse+1
                local packet=table.concat({"D2",session,level,pulse,s.received,q and q.seq or 0,
                    q and q.id or "-",q and q.speaker or "-",q and q.path or "-"},"|")
                if peers then peers.publish(key,"dialogue.out",packet) else publish("dialogue.out",packet) end
                s.nextSend=now+0.3
            end
        end
    end
    local function move(pc)
        if worldAddress then movement.tick(pc,actors,level,game:GetRealTimeSeconds(pc)) end
    end
    local function positions() return movement.probe(game:GetRealTimeSeconds(controller)) end
    local api={tick=tick,stats=stats,move=move,render=movement.render,release=movement.release,positions=positions,
        poseTools=poses,actors=function() return actors end,seat=seat}
    _G.HydroDialogue=api
    return api
end
