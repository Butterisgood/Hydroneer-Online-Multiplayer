-- One starter HydroTruck per test world. The host arbitrates the seat. The
-- driver runs the game's suspension and controls, the observer moves its own
-- copy of the same truck and attaches the existing remote HydroGuy to it.
local function valid(o) return o and o:IsValid() end
local function same(a,b) return valid(a) and valid(b) and a:GetAddress()==b:GetAddress() end
local function bit(b) return b and 1 or 0 end
local function angle(a,b,t) return a+((b-a+180)%360-180)*t end
local wheels=dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/TruckWheels.lua")
local function snapshot(v,stamp)
    local p,r=v:K2_GetActorLocation(),v:K2_GetActorRotation()
    local s=v.Body:GetPhysicsLinearVelocity(FName("None"))
    local w=v.Body:GetPhysicsAngularVelocityInDegrees(FName("None"))
    local body={p.X,p.Y,p.Z,r.Pitch,r.Yaw,r.Roll,v.Fuel,v.SteeringAngle,bit(v.bHeadlightsOn),s.X,s.Y,s.Z,bit(v.bIgnition),w.X,w.Y,w.Z,stamp}
    wheels.capture(v,body)
    return body
end
local function decode(line)
    if not line or #line>640 then return end
    local format,seq,crouch,claim,active,ack,owner,base,data=line:match("^T([45]) (%d+) ([01]) (%d+) ([01]) (%d+) ([AB%-]) (%S+) (.+)$")
    if not seq then return end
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
        ack=tonumber(ack),owner=owner,anchor=anchor,body=values[1] and values or nil}
end
return function(seat,take,publish,playing)
    local peer=seat=="A" and "B" or "A"
    local game=StaticFindObject("/Script/Engine.Default__GameplayStatics")
    local highlight=StaticFindObject("/Game/WorldObj/Items/BPFL_Item.Default__BPFL_Item_C")
    local movement=dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/TruckMotion.lua")()
    local v,world,worldId,nextScan,seq=nil,nil,nil,0,0
    local truckRevision
    local fleet={}
    local owner,claim,ack,localWasDriving="-",0,0,false
    local lastPeer=-1
    local lastSeen,remoteCrouch,target,lastRender=0,false,nil,nil
    local ignoredClaim,release,contactUntil=0,nil,0
    local rider,anchor,seatTruck,seatActor,controller,suppressed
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
            owner,localWasDriving,target,release="-",false,nil,nil
            movement.reset()
            rider,anchor,seatTruck,seatActor,suppressed=nil,nil,nil,nil,false
            lastSeen,lastRender,remoteCrouch=now,nil,false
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
        -- The wire currently identifies a single starter truck. Do not bind a
        -- different chassis on each seat when a save contains several.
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
    local function bedRender(t)
        if not valid(rider) or not anchor then return end
        local root=rider.RootComponent
        local p,r=root.RelativeLocation,root.RelativeRotation
        root:K2_SetRelativeLocationAndRotation({X=p.X+(anchor[1]-p.X)*t,Y=p.Y+(anchor[2]-p.Y)*t,Z=p.Z+(anchor[3]-p.Z)*t},
            {Pitch=angle(r.Pitch,anchor[4],t),Yaw=angle(r.Yaw,anchor[5],t),Roll=angle(r.Roll,anchor[6],t)},false,{},true)
    end
    local function gateHint()
        if not valid(controller) or not valid(controller.HUD) then return end
        local looking=same(controller.LastThingLookingAt,v)
        local block=owner==peer and looking
        if block and controller.HUD.VehicleTipBox:IsVisible() then controller.HUD:VehicleTipBoxShow(false)
        elseif suppressed and not block and looking and owner=="-" then controller.HUD:VehicleTipBoxShow(true) end
        suppressed=block
    end
    local function render()
        if not valid(v) or not valid(world) then return end
        local now=game:GetRealTimeSeconds(v)
        local dt=lastRender and math.max(0,now-lastRender) or 1
        lastRender=now
        local t=1-math.exp(-dt/0.045)
        bedRender(t)
        gateHint()
    end
    local function orderMovement(char)
        if not valid(v) then return end
        -- World timers run after CharacterMovement. Move the observed chassis
        -- in its own actor tick so the local walking capsule consumes that
        -- exact transform when Unreal updates its movement base this frame.
        if not tickSource then
            RegisterHook("/Game/VehiclesV2/BP_HydroTruck.BP_HydroTruck_C:ReceiveTick",function(ctx)
                if not playing() or not target or not valid(v) or ctx:get():GetAddress()~=v:GetAddress() then return end
                if valid(controller) and same(controller.Pawn,v) then return end
                local moving=owner~="-" or target[10]^2+target[11]^2+target[12]^2>16
                local frame=moving and movement.sample(game:GetRealTimeSeconds(v)) or target
                place(frame)
                if not previousWheels or previousWheels[8]~=frame[8] then
                    v.SteeringAngle=frame[8]
                    v:SetSteeringRotation()
                    v:SetSteeringWheelAngle()
                end
                wheels.render(v,frame,previousWheels)
                previousWheels=frame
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
        if not target or owner~=peer or now<contactUntil or not same(c.Pawn,char) or onBed(char) then return end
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
    local function tick(c,char)
        controller=c
        local now=game:GetRealTimeSeconds(c)
        resolve(c,now)
        orderMovement(char)
        local packet=decode(take("truck.in"))
        if packet and packet.seq>lastPeer then
            lastSeen,lastPeer,remoteCrouch,anchor=now,packet.seq,packet.crouch,packet.anchor
        else packet=nil end
        if now-lastSeen>2 then anchor=nil; remoteCrouch=false end
        local driving=same(c.Pawn,v)
        if driving and not localWasDriving then claim=claim+1; release=nil end
        if localWasDriving and not driving and valid(v) then release=snapshot(v,now) end
        local function eject()
            c:ExitVehicle(v)
            driving=false
        end
        if seat=="A" then
            if owner=="B" and driving then eject() end
            if driving then owner="A"; target=nil
            elseif owner=="A" then owner="-" end
            if packet and valid(v) then
                if packet.claim>ack then
                    ack=packet.claim
                    if owner~="A" and packet.active and packet.body then owner="B"
                    else ignoredClaim=ack end
                end
                if owner=="B" and packet.claim==ack and packet.claim~=ignoredClaim then
                    mirror(packet.body)
                    if not packet.active then
                        owner="-"
                        if target then
                            place()
                            if target[10]^2+target[11]^2+target[12]^2>16 then
                                v:FreezePhysics(false)
                                v.Body:SetPhysicsLinearVelocity({X=target[10],Y=target[11],Z=target[12]},false,FName("None"))
                                v.Body:SetPhysicsAngularVelocityInDegrees({X=target[14],Y=target[15],Z=target[16]},false,FName("None"))
                            end
                        end
                        target=nil
                    end
                end
            end
            if owner=="B" and now-lastSeen>2 then owner="-"; ignoredClaim=ack; target=nil end
        else
            if packet then owner,ack=packet.owner,packet.ack end
            if driving and (owner=="A" or (ack>=claim and owner~="B") or now-lastSeen>2) then eject() end
            if driving then target=nil
            elseif packet and packet.body and (owner~="B" or ack~=claim) then
                release=nil
                mirror(packet.body)
            end
            if now-lastSeen>2 then owner="-"; target=nil end
        end
        localWasDriving=driving
        bump(c,char,now)
        seq=seq+1
        local b
        if valid(v) then
            if seat=="A" then b=owner=="B" and target or snapshot(v,now)
            elseif driving then b=snapshot(v,now)
            elseif release then b=release end
        end
        local nums={}
        if b then for i,n in ipairs(b) do nums[i]=string.format("%.5f",n) end end
        local format=b and not b[25] and "T4" or "T5"
        publish("truck.out",string.format("%s %d %d %d %d %d %s %s %s",format,seq,bit(char.bIsCrouched),claim,
            bit(driving),ack,owner,driving and "-" or bedPose(char),b and table.concat(nums," ") or "-"))
    end
    local function riding() return valid(v) and (owner==peer or anchor~=nil) end
    local function present(a)
        if not valid(a) then return end
        if a.bIsCrouched~=remoteCrouch then
            a.bIsCrouched=remoteCrouch
            a:OnRep_IsCrouched()
        end
        local driver=owner==peer and valid(v)
        if valid(seatTruck) and (not driver or not same(seatActor,a)) then
            -- A mirrored truck has no local driving controller. Native detach
            -- can then remove slot zero without possessing the observer's pawn.
            seatTruck.PlayerController=seatActor.Controller
            seatTruck:DetachPawnFromVehicle()
            seatTruck.bCanHighlight=true
            seatActor:SetActorEnableCollision(false)
            seatTruck,seatActor=nil,nil
        end
        if not driver and a["InVehicle?"] and valid(a.CurrentVehicle) then
            local old=a.CurrentVehicle
            old.PlayerCharacter=a
            old:PostPlayerAttached(false)
            a:K2_DetachFromActor(1,1,1)
        end
        if rider and (not anchor or driver or not same(rider,a)) then
            if valid(rider) then rider:K2_DetachFromActor(1,1,1) end
            rider=nil
        end
        if driver and not same(seatActor,a) then
            if valid(highlight) then highlight:ForceStopHighlight(controller,v,controller) end
            if same(controller.LastThingLookingAt,v) then controller:UnhighlightObject() end
            v.bCanHighlight=false
            v.PlayerCharacter=a
            v.PlayerController=a.Controller
            v:AttachPawnToVehicle(a,0)
            v:PostPlayerAttached(true)
            a:SetActorEnableCollision(false)
            seatTruck,seatActor=v,a
        elseif not driver and anchor and valid(v) and not same(rider,a) then
            a:K2_AttachToComponent(v.Body,FName("None"),1,1,1,false)
            rider=a
            bedRender(1)
        end
    end
    local function release(a)
        local mirrored=target~=nil
        owner,target,anchor="-",nil,nil
        present(a)
        if valid(basedCharacter) and valid(basedVehicle) then
            basedCharacter.CharacterMovement:RemoveTickPrerequisiteActor(basedVehicle)
        end
        if mirrored and valid(v) then v:FreezePhysics(false) end
        if suppressed and valid(controller) and valid(v) then gateHint() end
    end
    return {tick=tick,render=render,present=present,riding=riding,release=release}
end
