-- Use the game's modular character, material initialization and animation blueprint.
local fields={
    "BodyID_34_664A32D544468657C4B0528CBBF3C8C1",
    "HeadIndex_41_F7A8306047D392D519844CB44ACBA1EA",
    "HatIndex_46_5A26B6F546386DF6D7D6EF8384777924",
    "ShirtIndex_47_73103F0041B26256525A808D8A26DE3D",
    "PantsIndex_48_9D3936EF48E6F8DDEE4B9786F0F10AEC",
    "HatColor_58_C82C5F884CE1412951BB228598F9F8BA",
    "ShirtColor_59_B2A2A45C4DB20F7623A35F868780FA5D",
    "PantsColor_60_07AF102049B83A0645E438B94D0D8E8D",
    "HairIndex_39_24DDA38E4EA1ABB1DFA6A1B364036D05",
    "BeardIndex_42_94F01A1947F017ABB4B3959FF0DC0852",
    "SkinColor_27_42A4D6A644C5F6C76FF7C488A72644FC",
    "HairColor_26_1B40F3104B9B7C889AE6D1AFB261AE3F",
    "PlayerVoicePitch_63_B996F3A3444E2CB22D138C9F81893066",
}
local function valid(a) return a and a:IsValid() end
local function transform(t)
    local p,r,s=t.Translation,t.Rotation,t.Scale3D
    return {Translation={X=p.X,Y=p.Y,Z=p.Z},Rotation={X=r.X,Y=r.Y,Z=r.Z,W=r.W},Scale3D={X=s.X,Y=s.Y,Z=s.Z}}
end
local function readStyle(pawn)
    local values={}
    local style=pawn.Style
    for i,key in ipairs(fields) do
        local v=style[key]
        values[i]=type(v)=="number" and tostring(v) or v:ToString()
    end
    return table.concat(values,",")
end
local function styleFrom(token)
    local style,i={},0
    for v in token:gmatch("[^,]+") do
        i=i+1
        local key=fields[i]
        if not key then return end
        if key:find("Index") or key:find("Pitch") then
            local n=tonumber(v)
            if not n or math.abs(n)>1000 then return end
            style[key]=n
        else
            if #v>64 or not v:match("^[%w _%-]+$") then return end
            style[key]=FName(v)
        end
    end
    if i==#fields then return style end
end
return function(seat,take,publish,smooth,contents,gameEvents)
    local fishing=dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/FishingBobber.lua")
    local peerBobber,shownBobber
    local avatar,styled,carried,prop,remoteStyle,lastLook,peerLook,ownPawn
    local ownStyle,heldAddress,meshName
    local heldClass="none"
    local nextStyleAt,nextReportAt=0,0
    local action,actionSeq,lastMontage,lastTime="none",0,nil,0
    local seenUse,peerClass,peerAction,peerSeq=nil,nil,nil,nil
    if gameEvents then gameEvents.onStyleChanged(function() nextStyleAt=0 end) end
    local function detach()
        shownBobber=nil
        if carried then
            carried.displayActor=nil
            if carried.detachCargo then carried.detachCargo() end
        end
        if valid(avatar) and valid(prop) then
            avatar:UpdateProxyItem(prop,false)
            if carried and carried.isCart then avatar["UsingCart?"]=false end
        end
        if valid(prop) then prop:K2_DestroyActor() end
        if carried and valid(carried.actor) then carried.actor:SetActorHiddenInGame(false) end
        if valid(avatar) and carried then
            local anim=avatar.Mesh:GetAnimInstance()
            if valid(anim) then anim:ClearPose(); anim["HasPose?"]=false; anim["IsTwoHanded?"]=false end
        end
        carried,prop=nil,nil
    end
    local function showHeld(c,rec)
        if carried~=rec then
            detach()
            if not rec then return end
            local source=rec.actor
            local p=avatar:K2_GetActorLocation()
            local a=c:GetWorld():SpawnActor(source:GetClass(),{X=p.X,Y=p.Y,Z=p.Z},{Pitch=0,Yaw=0,Roll=0})
            if not valid(a) then return end
            carried,prop=rec,a
            rec.displayActor=a
            a.SpawnType=2
            if rec.class=="BP_Rod_C" and a.Type~=source.Type then
                a.Type=source.Type
                a:SetUpRod()
            end
            a:ToggleSave(false)
            a:SetActorEnableCollision(false)
            a.RootComponent:SetSimulatePhysics(false)
            a:ToggleOnlyOwnerSee(false)
            avatar:UpdateProxyItem(a,true)
            a:SetActorHiddenInGame(false)
            source:SetActorHiddenInGame(true)
            if rec.isCart and valid(avatar.CartSocket) then
                avatar["UsingCart?"]=true
                a:K2_AttachToComponent(avatar.CartSocket,FName("None"),2,2,0,false)
                a.RootComponent:K2_SetRelativeTransform(transform(source.HoldOffset),false,{},true)
            elseif not valid(a:GetAttachParentActor()) then
                a:K2_AttachToComponent(avatar.Mesh,source.Socket,2,2,2,false)
                a.RootComponent:K2_SetRelativeTransform(transform(source.ProxyOffset),false,{},true)
            end
        end
        if rec and valid(prop) then
            if not rec.actor.bHidden then rec.actor:SetActorHiddenInGame(true) end
            contents.apply(prop,rec.class,contents.read(rec.actor,rec.class))
            if peerSeq and peerSeq~=seenUse and peerClass==rec.class then
                seenUse=peerSeq
                local montage=peerAction=="primary" and prop.PrimaryUseAnim or peerAction=="secondary" and prop.SecondaryUseAnim
                if valid(montage) then avatar:PlayMontage(montage) end
            end
        end
    end
    local function publishLocalLook(c,pawn,address,now)
        if ownPawn~=address then
            ownPawn=address
            nextStyleAt,heldAddress,lastMontage=0,nil,nil
            if seat=="B" then
                -- The playtest clones one profile. Preserve its coloring on the alternate outfit.
                pawn:UpdateClothingShirtMesh(2)
                pawn:UpdateClothingPantsMesh(2)
                pawn:RefreshClothingColor()
            end
        end
        local refreshStyle=now>=nextStyleAt
        if refreshStyle then
            ownStyle=readStyle(pawn)
            nextStyleAt=now+0.5
        end
        local held=c.CarryingItem
        local itemAddress=valid(held) and held:GetAddress() or nil
        if itemAddress~=heldAddress or refreshStyle then
            heldAddress=itemAddress
            heldClass=itemAddress and held:GetClass():GetFName():ToString() or "none"
        end
        -- Only the held tool's primary and secondary montages go on this channel.
        local anim=itemAddress and pawn.Mesh:GetAnimInstance()
        local montage=valid(anim) and anim:GetCurrentActiveMontage()
        if valid(montage) then
            local addr=montage:GetAddress()
            local t=anim:Montage_GetPosition(montage)
            if addr~=lastMontage or t+0.03<lastTime then
                action="none"
                if valid(held.PrimaryUseAnim) and addr==held.PrimaryUseAnim:GetAddress() then action="primary"
                elseif valid(held.SecondaryUseAnim) and addr==held.SecondaryUseAnim:GetAddress() then action="secondary" end
                if action~="none" then actionSeq=actionSeq+1 end
            end
            lastMontage,lastTime=addr,t
        else lastMontage=nil end
        local look=ownStyle.."|"..heldClass.."|"..action.."|"..actionSeq
        if heldClass=="BP_Rod_C" then look=look..fishing.capture(held) end
        if look~=lastLook then publish("look.out",look); lastLook=look end
    end
    return function(c,pawn,rec,pose,incoming)
        local now,address=os.clock(),pawn:GetAddress()
        if take then
            publishLocalLook(c,pawn,address,now)
            incoming=take("look.in")
        else
            ownPawn=address
        end
        if incoming then
            local style,cl,act,n,extra=incoming:match("^([^|]+)|([%w_]+)|(%a+)|(%d+)(.*)$")
            if style and (extra=="" or (cl=="BP_Rod_C" and extra:sub(1,1)=="|")) then
                peerLook,peerClass,peerAction,peerSeq=style,cl,act,tonumber(n)
                peerBobber=cl=="BP_Rod_C" and fishing.decode(extra) or nil
            end
        end
        if pose and (not valid(avatar) or styled~=ownPawn) then
            detach()
            if valid(avatar) then avatar:K2_DestroyActor() end
            avatar=c:GetWorld():SpawnActor(pawn:GetClass(),pose.loc,{Pitch=0,Yaw=pose.yaw,Roll=0})
            avatar:SetActorEnableCollision(false)
            avatar.CharacterMovement:SetComponentTickEnabled(false)
            avatar.Mesh.VisibilityBasedAnimTickOption=0
            avatar.VoxelInvoker:Deactivate()
            avatar:ToggleOwnerNoSee(false)
            styled,remoteStyle,meshName=ownPawn,nil,nil
            nextReportAt=0
        end
        if not valid(avatar) then return end
        if peerLook and peerLook~=remoteStyle then
            local style=styleFrom(peerLook)
            if style then
                avatar:InitStyle(style)
                avatar:ToggleOwnerNoSee(false)
                remoteStyle=peerLook
                meshName=nil
            end
        end
        showHeld(c,rec)
        if rec and rec.class=="BP_Rod_C" and valid(prop) and shownBobber~=peerBobber then
            fishing.apply(prop,peerBobber,shownBobber)
            shownBobber=peerBobber
        end
        if pose then
            avatar.CharacterMovement.Velocity=pose.velocity
            avatar.RootComponent.ComponentVelocity=pose.velocity
            avatar.CharacterMovement.MovementMode=pose.state=="air" and 3 or 1
            smooth(avatar,c,pose.seq,pose.loc,pose.yaw)
            if publish and now>=nextReportAt then
                nextReportAt=now+0.25
                meshName=meshName or avatar.Mesh.SkeletalMesh:GetFullName()
                local p=avatar:K2_GetActorLocation()
                publish("applied.txt",string.format("%s %.2f %.2f %.2f %s %s %s",pose.seq,p.X,p.Y,p.Z,meshName,pose.seat,pose.state))
            end
        end
        if not take then return end
        local appearanceRequest=take("appearance.request")
        if appearanceRequest then
            local a=avatar.Mesh:GetAnimInstance()
            local animation="animation "..a:GetFullName()
            local movement="speed "..tostring(a.Speed).." moving "..tostring(a["isMoving?"]).." mode "..tostring(a.MovementMode)
            if #appearanceRequest==32 and appearanceRequest:match("^%x+$") then
                publish("appearance-"..appearanceRequest..".txt",animation.."\n"..movement)
            else
                local rows={ "source "..readStyle(pawn),"peer "..tostring(remoteStyle),"applied "..readStyle(avatar),
                "shirt "..avatar.Mesh_Shirt:GetMaterial(0):GetFullName(),animation,
                "controller "..tostring(avatar.Controller:GetFullName()),"held "..(carried and carried.class or "-"),
                "world hidden "..tostring(carried and carried.actor.bHidden),"has pose "..tostring(a["HasPose?"]),
                movement,
                "socket "..(valid(prop) and prop.RootComponent:GetAttachSocketName():ToString() or "-"),
                "parent "..(valid(prop) and prop:GetAttachParentActor():GetFullName() or "-"),
                "hold pose "..tostring(a.Pose:GetFullName()),"use "..tostring(seenUse).." "..tostring(peerAction) }
                publish("appearance.txt",table.concat(rows,"\n"))
            end
        end
        if take("shot.request") then StaticFindObject("/Script/Engine.Default__KismetSystemLibrary"):ExecuteConsoleCommand(c,"shot",c) end
    end,function() return valid(avatar) and avatar or nil end,function()
        detach()
        if valid(avatar) then avatar:K2_DestroyActor() end
        avatar=nil
        peerLook,remoteStyle,peerBobber,peerSeq,peerClass,seenUse=nil,nil,nil,nil,nil,nil
    end
end
