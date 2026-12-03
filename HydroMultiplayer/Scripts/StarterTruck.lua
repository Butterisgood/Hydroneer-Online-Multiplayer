-- One driveable chassis. The host arbitrates the seat and the driver runs
-- native suspension and controls. Observers interpolate the driver’s copy.
local function valid(o) return o and o:IsValid() end
local function same(a,b) return valid(a) and valid(b) and a:GetAddress()==b:GetAddress() end
local function bit(b) return b and 1 or 0 end
local function angle(a,b,t) return a+((b-a+180)%360-180)*t end
local function snapshot(wheels,none,v,stamp)
    local p,r=v:K2_GetActorLocation(),v:K2_GetActorRotation()
    local s=v.Body:GetPhysicsLinearVelocity(none)
    local w=v.Body:GetPhysicsAngularVelocityInDegrees(none)
    local body={p.X,p.Y,p.Z,r.Pitch,r.Yaw,r.Roll,v.Fuel,v.SteeringAngle,bit(v.bHeadlightsOn),s.X,s.Y,s.Z,bit(v.bIgnition),w.X,w.Y,w.Z,stamp}
    wheels.capture(v,body)
    return body
end
local function parseAnchor(base)
    local anchor
    if base~="-" then
        anchor={}
        for word in base:gmatch("[^,]+") do
            local n=tonumber(word)
            if not n or n~=n or math.abs(n)>1200 then return end
            anchor[#anchor+1]=n
        end
        if #anchor~=6 then return end
    end
    return anchor, true
end
local function decode(line)
    if not line or #line>640 then return end
    local format,seq,crouch,claim,active,ack,owner,base,data=line:match("^T([45]) (%d+) ([01]) (%d+) ([01]) (%d+) ([AB%-]) (%S+) (.+)$")
    if not seq then return end
    local anchor,ok=parseAnchor(base)
    if not ok then return end
    local values={}
    if data~="-" then
        for field in data:gmatch("%S+") do
            local n=tonumber(field)
            if not n or n~=n or math.abs(n)>10000000 then return end
            values[#values+1]=n
        end
        if #values~=(format=="5" and 25 or 17) then return end
        if format=="5" then
            for i=18,21 do
                if math.abs(values[i])>180.01 or math.abs(values[i+4])>500 then return end
            end
        end
    end
    return {seq=tonumber(seq),crouch=crouch=="1",claim=tonumber(claim),active=active=="1",
        ack=tonumber(ack),owner=owner,anchor=anchor,base=base,body=values[1] and values or nil}
end
return function(seat,take,publish,playing,options)
    local wheels=dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/TruckWheels.lua")
    local none=FName("None")
    local null=options and StaticFindObject("/Script/Engine.Default__Actor").Owner
    local host=seat=="A"
    local peers=host and (options and options.peers or _G.HydroPeers)
    local peer=host and (peers and "P2" or "B") or "A"
    local selfId=seat
    local game=StaticFindObject("/Script/Engine.Default__GameplayStatics")
    local highlight=StaticFindObject("/Game/WorldObj/Items/BPFL_Item.Default__BPFL_Item_C")
    local movement=dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/TruckMotion.lua")()
    local v,world,worldId,nextScan,seq=nil,nil,nil,0,0
    local truckRevision
    local fleet={}
    local starterResolved,steeringAvailable=false,true
    local owner,claim,ack,localWasDriving="-",0,0,false
    local lastSeen,target,lastRender=0,nil,nil
    local release,contactUntil=nil,0
    local remotes,riders={},{}
    local seatTruck,seatActor,controller,suppressed
    local tickSource,basedCharacter,basedVehicle
    local previousWheels
    local function onBed(char)
        if not valid(v) or char.CharacterMovement:IsFalling() then return false end
        local base=char.CharacterMovement:GetMovementBase()
        return valid(base) and same(base:GetOwner(),v)
    end
    local function bedPose(char)
        if not onBed(char) then return "-" end
        local p,o=char:K2_GetActorLocation(),v:K2_GetActorLocation()
        local d={X=p.X-o.X,Y=p.Y-o.Y,Z=p.Z-o.Z}
        local x,y,z=v:GetActorForwardVector(),v:GetActorRightVector(),v:GetActorUpVector()
        local f,r,u=char:GetActorForwardVector(),char:GetActorRightVector(),char:GetActorUpVector()
        local function dot(a,b) return a.X*b.X+a.Y*b.Y+a.Z*b.Z end
        return string.format("%.2f,%.2f,%.2f,%.2f,%.2f,%.2f",dot(d,x),dot(d,y),dot(d,z),
            math.deg(math.asin(math.max(-1,math.min(1,dot(f,z))))),math.deg(math.atan(dot(f,y),dot(f,x))),
            math.deg(math.atan(-dot(r,z),dot(u,z))))
    end
    local function resolve(c,now)
        local w=c:GetWorld()
        if worldId~=w:GetAddress() then
            world,worldId,nextScan=w,w:GetAddress(),0
            fleet,v,truckRevision={},nil,nil
            starterResolved,steeringAvailable=false,true
            owner,localWasDriving,target,release="-",false,nil,nil
            movement.reset()
            remotes,riders,seatTruck,seatActor,suppressed={},{},nil,nil,false
            lastSeen,lastRender=now,nil
        end
        if options then v=options.actor(); return end
        if starterResolved then
            if not valid(v) or v:IsActorBeingDestroyed() then v=nil end
            return
        end
        local revision=_G.HydroActorRevision and _G.HydroActorRevision("BP_HydroTruck_C")
        if now>=nextScan or revision~=truckRevision then
            nextScan=now+(revision and 31.7 or 3.7)
            truckRevision=revision
            fleet={}
            for _,a in ipairs(FindAllOf("BP_HydroTruck_C") or {}) do
                if valid(a) and a:GetClass():GetFName():ToString()=="BP_HydroTruck_C" and same(a:GetWorld(),w) then
                    fleet[#fleet+1]=a
                end
            end
        end
        for i=#fleet,1,-1 do
            if not valid(fleet[i]) or fleet[i]:IsActorBeingDestroyed() then table.remove(fleet,i) end
        end
        -- Pin the original singleton. Additional trucks use host-assigned
        -- fleet IDs, including every truck in a save that starts with several.
        if #fleet>0 then starterResolved=true end
        v=#fleet==1 and fleet[1] or nil
    end
    local function mirror(body)
        if not body or not valid(v) then target=nil; return end
        if not target then
            movement.reset()
            previousWheels=nil
        end
        target=body
        movement.push(body,game:GetRealTimeSeconds(v))
        if v.Body:IsSimulatingPhysics(FName("None")) then v.Body:SetSimulatePhysics(false) end
        if math.abs(v.Fuel-body[7])>0.00001 then v.Fuel=body[7]; v:FuelVisualHeight() end
        if v.bHeadlightsOn~=(body[9]==1) then v:SetHeadlights(body[9]==1) end
        v.bIgnition=body[13]==1
    end
    local function place(b)
        local p,r=v:K2_GetActorLocation(),v:K2_GetActorRotation()
        b=b or target
        local dx,dy,dz=b[1]-p.X,b[2]-p.Y,b[3]-p.Z
        if math.abs(dx)+math.abs(dy)+math.abs(dz)<0.015 and
            math.abs(angle(r.Pitch,b[4],1)-r.Pitch)+math.abs(angle(r.Yaw,b[5],1)-r.Yaw)+math.abs(angle(r.Roll,b[6],1)-r.Roll)<0.015 then return end
        v:K2_SetActorLocationAndRotation({X=b[1],Y=b[2],Z=b[3]},
            {Pitch=b[4],Yaw=b[5],Roll=b[6]},false,{},true)
    end
    local function bedRender(rider,anchor,t)
        if not valid(rider) or not anchor then return end
        local root=rider.RootComponent
        local p,r=root.RelativeLocation,root.RelativeRotation
        root:K2_SetRelativeLocationAndRotation({X=p.X+(anchor[1]-p.X)*t,Y=p.Y+(anchor[2]-p.Y)*t,Z=p.Z+(anchor[3]-p.Z)*t},
            {Pitch=angle(r.Pitch,anchor[4],t),Yaw=angle(r.Yaw,anchor[5],t),Roll=angle(r.Roll,anchor[6],t)},false,{},true)
    end
    local function gateHint()
        if not valid(controller) or not valid(controller.HUD) then return end
        local looking=same(controller.LastThingLookingAt,v)
        local block=owner~="-" and owner~=selfId and looking
        if block and controller.HUD.VehicleTipBox:IsVisible() then controller.HUD:VehicleTipBoxShow(false)
        elseif suppressed and not block and looking and owner=="-" then controller.HUD:VehicleTipBoxShow(true) end
        suppressed=block
    end
    local function drawChassis(now)
        if not target or not valid(v) or (valid(controller) and same(controller.Pawn,v)) then return end
        local moving=owner~="-" or target[10]^2+target[11]^2+target[12]^2>16
        if options and not moving and previousWheels==target then return end
        local frame=moving and movement.sample(now) or target
        place(frame)
        if not previousWheels or previousWheels[8]~=frame[8] then
            v.SteeringAngle=frame[8]
            if options then
                if steeringAvailable then
                    steeringAvailable=pcall(function() v:SetSteeringRotation() end)
                end
            else
                v:SetSteeringRotation()
                v:SetSteeringWheelAngle()
            end
        end
        wheels.render(v,frame,previousWheels)
        previousWheels=frame
    end
    local function render()
        if not valid(v) or not valid(world) then return end
        local now=game:GetRealTimeSeconds(v)
        if options then drawChassis(now) end
        local dt=lastRender and math.max(0,now-lastRender) or 1
        lastRender=now
        local t=1-math.exp(-dt/0.045)
        for id,rider in pairs(riders) do
            local r=remotes[id]
            if r then bedRender(rider,r.anchor,t) end
        end
        gateHint()
    end
    local function orderMovement(char)
        if options or not valid(v) then return end
        -- World timers run after CharacterMovement. Move the observed chassis
        -- in its own actor tick so the local walking capsule consumes that
        -- exact transform when Unreal updates its movement base this frame.
        if not tickSource then
            RegisterHook("/Game/VehiclesV2/BP_HydroTruck.BP_HydroTruck_C:ReceiveTick",function(ctx)
                if playing() and valid(v) and ctx:get():GetAddress()==v:GetAddress() then
                    drawChassis(game:GetRealTimeSeconds(v))
                end
            end)
            tickSource=true
        end
        if not same(char,basedCharacter) or not same(v,basedVehicle) then
            if valid(basedCharacter) and valid(basedVehicle) then basedCharacter.CharacterMovement:RemoveTickPrerequisiteActor(basedVehicle) end
            char.CharacterMovement:AddTickPrerequisiteActor(v)
            basedCharacter,basedVehicle=char,v
        end
    end
    local function bump(c,char,now)
        if not target or owner=="-" or owner==selfId or now<contactUntil or not same(c.Pawn,char) or onBed(char) then return end
        local vx,vy=target[10],target[11]
        local speed=math.sqrt(vx*vx+vy*vy)
        if speed<100 then return end
        local at=char:K2_GetActorLocation()
        local truck=v:K2_GetActorLocation()
        local dx,dy=at.X-truck.X,at.Y-truck.Y
        if dx*dx+dy*dy>650^2 or dx*vx+dy*vy<=0 or math.abs(at.Z-truck.Z)>230 then return end
        local radius=char.CapsuleComponent:GetScaledCapsuleRadius()
        -- Query the actual chassis at the walking capsule's lower hemisphere.
        local point={X=at.X,Y=at.Y,Z=at.Z-char.CapsuleComponent:GetScaledCapsuleHalfHeight()+radius}
        local distance=v.Body:GetClosestPointOnCollision(point,{},FName("None"))
        if distance<0 or distance>radius+math.min(60,speed*0.055) then return end
        local velocity=char:GetVelocity()
        local delta=speed-(vx*velocity.X+vy*velocity.Y)/speed
        if delta<60 then return end
        contactUntil=now+0.8
        char.CharacterMovement:AddImpulse({X=vx/speed*delta,Y=vy/speed*delta,Z=math.min(speed*0.40,360)},true)
        publish("truck-impact.txt",string.format("%d %.1f %.1f %.1f %.1f",seq,vx,vy,at.X,at.Y))
    end
    local function state(id)
        local r=remotes[id]
        if not r then r={seq=-1,ack=0}; remotes[id]=r end
        return r
    end
    local function updateState(r,p,now)
        r.seq,r.crouch,r.anchor,r.base,r.seen=p.seq,p.crouch,p.anchor,p.base,now
    end
    local function releaseDriver()
        if target and valid(v) then
            place()
            v:FreezePhysics(false)
            v.Body:SetPhysicsLinearVelocity({X=target[10],Y=target[11],Z=target[12]},false,FName("None"))
            v.Body:SetPhysicsAngularVelocityInDegrees({X=target[14],Y=target[15],Z=target[16]},false,FName("None"))
        end
        owner,target="-",nil
        movement.reset()
    end
    local function hostGuest(id,p,now)
        local r=state(id)
        if p and p.seq>r.seq then
            updateState(r,p,now)
            if valid(v) then
                if p.claim>r.ack then
                    r.ack=p.claim
                    if owner=="-" and p.active and p.body then owner=id end
                end
                if owner==id and p.claim==r.ack then
                    if p.body then mirror(p.body) end
                    if not p.active then releaseDriver() end
                end
            end
        end
        if not r.seen or now-r.seen>2 then
            r.anchor,r.crouch,r.base=nil,false,"-"
            if owner==id then releaseDriver() end
        end
    end
    local function receiveHost(now)
        local wire=take("truck.in")
        if not wire then return end
        local me,driver,others,core=wire:match("^U1;([1-9]%d*);([%w%-]+);([^;]*);(.+)$")
        if me and (#me>15 or (driver~="A" and driver~="-" and not driver:match("^P[1-9]%d*$"))) then return end
        local p=decode(core or wire)
        local r=state("A")
        if not p or p.seq<=r.seq then return end
        updateState(r,p,now)
        if me then
            selfId="P"..me
            local present={A=true}
            for entry in others:gmatch("[^|]+") do
                local id,crouch,base=entry:match("^(P[1-9]%d*):([01]):([%-,%d.]+)$")
                if id and id~=selfId then
                    local anchor,ok=parseAnchor(base)
                    if ok then
                        local other=state(id)
                        other.crouch,other.anchor=crouch=="1",anchor
                        present[id]=true
                    end
                end
            end
            for id in pairs(remotes) do if not present[id] then remotes[id]=nil end end
        end
        owner,ack,lastSeen=driver or p.owner,p.ack,now
        return p
    end
    local function tick(c,char)
        controller=c
        local now=game:GetRealTimeSeconds(c)
        resolve(c,now)
        orderMovement(char)
        local driving=same(c.Pawn,v)
        if driving and not localWasDriving then claim=claim+1; release=nil end
        if localWasDriving and not driving and valid(v) then release=snapshot(wheels,none,v,now) end
        if host then
            if driving and owner~="-" and owner~="A" then c:ExitVehicle(v); driving=false end
            if driving then owner="A"; target=nil
            elseif owner=="A" then owner="-" end
            if peers then
                for id in pairs(remotes) do
                    if not peers.has(id:sub(2)) then
                        if owner==id then releaseDriver() end
                        remotes[id]=nil
                    end
                end
                for _,id in ipairs(peers.ids()) do
                    hostGuest("P"..id,decode(peers.take(id,"truck.in")),now)
                end
            else
                hostGuest("B",decode(take("truck.in")),now)
            end
        else
            local p=receiveHost(now)
            if driving and ((owner~="-" and owner~=selfId) or (ack>=claim and owner~=selfId) or now-lastSeen>2) then
                c:ExitVehicle(v); driving=false
            end
            if driving then target=nil
            elseif p and p.body and (owner~=selfId or ack~=claim) then
                release=nil; mirror(p.body)
            end
            if now-lastSeen>2 then owner,target,remotes="-",nil,{} end
        end
        localWasDriving=driving
        bump(c,char,now)
        seq=seq+1
        local b
        if valid(v) then
            if host then b=(owner~="-" and owner~="A") and target or snapshot(wheels,none,v,now)
            elseif driving then b=snapshot(wheels,none,v,now)
            else b=release end
        end
        local nums={}
        if b then for i,n in ipairs(b) do nums[i]=string.format("%.5f",n) end end
        local base=driving and "-" or bedPose(char)
        local fmt=b and not b[25] and "T4" or "T5"
        local head=string.format("%s %d %d %d %d ",fmt,seq,bit(char.bIsCrouched),claim,bit(driving))
        local tail=" "..base.." "..(b and table.concat(nums," ") or "-")
        if peers then
            local extras={}
            for _,id in ipairs(peers.ids()) do
                local r=remotes["P"..id]
                extras[#extras+1]="P"..id..":"..bit(r.crouch)..":"..(r.base or "-")
            end
            local roster=table.concat(extras,"|")
            for _,id in ipairs(peers.ids()) do
                local key="P"..id
                local packet=head..remotes[key].ack.." "..(owner==key and "B" or owner=="-" and "-" or "A")..tail
                peers.publish(id,"truck.out","U1;"..id..";"..owner..";"..roster..";"..packet)
            end
        else
            local wireOwner=owner
            if owner:sub(1,1)=="P" then wireOwner=owner==selfId and "B" or "-" end
            publish("truck.out",head..(host and remotes.B.ack or ack).." "..wireOwner..tail)
        end
    end
    local function riding(id)
        local key=id and "P"..id or peer
        local r=remotes[key]
        return valid(v) and (owner==key or (r and r.anchor~=nil))
    end
    local function detachDriver()
        if valid(seatTruck) and valid(seatActor) then
            seatTruck.PlayerController=seatActor.Controller
            seatTruck:DetachPawnFromVehicle()
            if options then
                seatActor:K2_DetachFromActor(1,1,1)
                seatTruck.PlayerCharacter=null
                seatTruck.PlayerController=null
            end
            seatActor:SetActorEnableCollision(false)
        end
        if valid(seatTruck) then seatTruck.bCanHighlight=true end
        seatTruck,seatActor=nil,nil
    end
    local function present(primary,partyActor)
        local function avatar(id)
            if id==peer then return primary end
            if partyActor and id:sub(1,1)=="P" then return partyActor(id:sub(2)) end
        end
        local driver
        if owner~="-" and owner~=selfId and valid(v) then driver=avatar(owner) end
        if seatTruck and (not valid(driver) or not same(driver,seatActor) or not same(seatTruck,v)) then detachDriver() end
        for id,rider in pairs(riders) do
            local r=remotes[id]
            if not r or not r.anchor or id==owner or not same(avatar(id),rider) then
                if valid(rider) then rider:K2_DetachFromActor(1,1,1) end
                riders[id]=nil
            end
        end
        if valid(driver) and not same(driver,seatActor) then
            if valid(highlight) then highlight:ForceStopHighlight(controller,v,controller) end
            if same(controller.LastThingLookingAt,v) then controller:UnhighlightObject() end
            v.bCanHighlight=false
            v.PlayerCharacter=driver
            v.PlayerController=driver.Controller
            v:AttachPawnToVehicle(driver,0)
            v:PostPlayerAttached(true)
            driver:SetActorEnableCollision(false)
            seatTruck,seatActor=v,driver
        end
        for id,r in pairs(remotes) do
            local a=avatar(id)
            if valid(a) then
                if not options and a.bIsCrouched~=(r.crouch==true) then
                    a.bIsCrouched=r.crouch==true
                    a:OnRep_IsCrouched()
                end
                if id~=owner then
                    if a["InVehicle?"] and same(a.CurrentVehicle,v) then
                        local old=a.CurrentVehicle; old.PlayerCharacter=a; old:PostPlayerAttached(false)
                        a:K2_DetachFromActor(1,1,1)
                    end
                    if r.anchor and valid(v) and not riders[id] then
                        a:K2_AttachToComponent(v.Body,FName("None"),1,1,1,false)
                        riders[id]=a
                        bedRender(a,r.anchor,1)
                    end
                end
            end
        end
    end
    local function forget(a)
        if same(a,seatActor) then detachDriver() end
        for id,rider in pairs(riders) do
            if same(a,rider) then rider:K2_DetachFromActor(1,1,1); riders[id]=nil end
        end
    end
    local function releaseSession()
        local mirrored=target~=nil
        owner,target,remotes="-",nil,{}
        present(nil)
        if valid(basedCharacter) and valid(basedVehicle) then
            basedCharacter.CharacterMovement:RemoveTickPrerequisiteActor(basedVehicle)
        end
        if mirrored and valid(v) then v:FreezePhysics(false) end
        if suppressed and valid(controller) and valid(v) then gateHint() end
    end
    return {tick=tick,render=render,present=present,riding=riding,release=releaseSession,forget=forget,
        chassis=function() return v end,
        occupied=function() return owner~="-" or localWasDriving end}
end
