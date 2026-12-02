-- Session-local IDs cover loose, runtime-spawned items with a native physics mesh.
-- Host physics decides the resting pose. A guest can carry an item locally and
-- hands its release transform back to the host for the drop simulation.
return function(seat, mailbox, take, publish, contents, playing, gameEvents, truck)
    local tracked, byAddress, candidates = {}, {}, {}
    local anchors=dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/ItemAnchors.lua")(seat,tracked,truck)
    local nextId, tick, version, lastIncoming = 0, 0, 0, -1
    local previousHeader,previousBody
    local diagnosticsDirty=false
    local resourceCount=0
    local lastHeld, intentVersion = nil, 0
    local releases,acquisitions,pendingActors={},{},{}
    local acquireSerial=0
    local none = FName("None")
    local structures=dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/Structures.lua")(seat)
    local machines=seat=="B" and dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/MachineAuthority.lua")()
    local belts=dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/ConveyorPresentation.lua")(seat,tracked)
    local presentation=dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/MachinePresentation.lua")(seat,take,publish,tracked,byAddress,playing,belts)
    local logic=dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/LogicControls.lua")(seat,take,publish,tracked,byAddress,playing)
    local cleanup
    local holders=dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/HolderActions.lua")()
    local makeActions=dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/ContainerActions.lua")
    local actions=makeActions(seat,take,publish,contents,tracked)
    local legacy={owner="B",actions=actions,acquireAck=0,intentAck=0}
    local sessions,heldByOwner={},{}
    local party=seat=="A" and _G.HydroPeers
    local function syncSessions()
        local ids=party.ids()
        local present={}
        for _,id in ipairs(ids) do
            present[id]=true
            if not sessions[id] then
                local function read(name) return party.take(id,name) end
                local function send(name,value) return party.publish(id,name,value) end
                local function report(name,value)
                    if name:match("%.out$") then send(name,value)
                    else publish(name,value) end
                end
                sessions[id]={id=id,owner="P"..id,actions=makeActions(seat,read,report,contents,tracked),
                    cleanup=dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/Cleanup.lua")(seat,read,report,playing),
                    acquireAck=0,intentAck=0,new=true}
            end
        end
        for id,s in pairs(sessions) do
            if not present[id] then
                local held=heldByOwner[s.owner]
                if held then held.lastGuestTick=-100; held.forceSample=true end
                sessions[id]=nil
            end
        end
        return ids
    end
    local fishing=dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/FishingCatch.lua")(seat,actions,tracked,byAddress,publish,playing)
    local stations=dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/WorldStations.lua")(seat,actions,publish,playing)
    local craft=dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/CraftActions.lua")(seat,actions,tracked,byAddress,publish,playing)
    local resourceBase,rawBase
    local priorRaw={}
    local candidateByAddress,proxyOwners={},{}
    local census,censusIndex,nextCensus=nil,1,1
    local initialized=false
    local previousCensus=0
    local perf={calls=0,scan=0,snapshot=0,diagnostics=0}
    _G.HydroItemPerf=perf
    local primitive=StaticFindObject("/Script/Engine.PrimitiveComponent")
    -- Spread checks of committed buildings across updates. Held items, cargo,
    -- and builds within reach of either player still update every network tick.
    local auditTicks=18
    local distantAuditTicks=auditTicks*3
    local staticAuditTicks=90
    local guestBuckets={}
    if seat=="B" then
        for phase=0,auditTicks-1 do guestBuckets[phase]={} end
    end
    local function position(a)
        local p=a:K2_GetActorLocation()
        return {p.X,p.Y,p.Z}
    end
    local function near(p,player)
        return player and (p[1]-player[1])^2+(p[2]-player[2])^2+(p[3]-player[3])^2<450^2
    end
    local function valid(a) return a and a:IsValid() end
    local function at(a)
        local p,r=a:K2_GetActorLocation(),a:K2_GetActorRotation()
        return {p.X,p.Y,p.Z,r.Pitch,r.Yaw,r.Roll}
    end
    local function distance(a,b)
        return (a[1]-b[1])^2+(a[2]-b[2])^2+(a[3]-b[3])^2
    end
    local function place(rec,p)
        local actor=rec.actor
        if not valid(actor) then return end
        actor:K2_SetActorLocationAndRotation({X=p[1],Y=p[2],Z=p[3]},
            {Pitch=p[4],Yaw=p[5],Roll=p[6]},false,{},true)
    end
    local clock=StaticFindObject("/Script/Engine.Default__GameplayStatics")
    local cargo=seat=="B" and dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/CargoMotion.lua")(place)
    local function physics(rec,on)
        local mesh=rec.actor.RootComponent
        local was=mesh:IsSimulatingPhysics(none)
        if rec.originalPhysics==nil then rec.originalPhysics=was end
        if was~=on then mesh:SetSimulatePhysics(on) end
    end
    local function beltOverlap(rec,onBelt)
        -- The host handles belt movement and machine intake for its cargo.
        -- Leave mesh collision enabled for the guest's crosshair and pickup.
        if onBelt and rec.savedBeltOverlap==nil then
            local mesh=rec.actor.RootComponent
            rec.savedBeltOverlap=mesh:GetGenerateOverlapEvents()
            if rec.savedBeltOverlap then mesh:SetGenerateOverlapEvents(false) end
            rec.savedBeltCollision=mesh:GetCollisionEnabled()
            if rec.savedBeltCollision==3 then mesh:SetCollisionEnabled(1) end
        elseif not onBelt and rec.savedBeltOverlap~=nil then
            local mesh=rec.actor.RootComponent
            if rec.savedBeltCollision==3 then mesh:SetCollisionEnabled(3) end
            if rec.savedBeltOverlap then mesh:SetGenerateOverlapEvents(true) end
            rec.savedBeltOverlap,rec.savedBeltCollision=nil,nil
        end
    end
    local function velocity(actor)
        local mesh=actor.RootComponent
        local linear=mesh:GetPhysicsLinearVelocity(none)
        local angular=mesh:GetPhysicsAngularVelocityInDegrees(none)
        return {linear.X,linear.Y,linear.Z,angular.X,angular.Y,angular.Z}
    end
    local function poseString(p)
        return string.format("%.2f %.2f %.2f %.2f %.2f %.2f",table.unpack(p))
    end
    local recordFields={__index=function(r,key)
        if key=="actor" then return r.reference.actor end
    end}
    local function record(a)
        local cls=a:GetClass()
        local class=cls:GetFName():ToString()
        local asset=cls:GetFullName():match(" (/Game/[^ ]+)$") or "-"
        local resource=valid(resourceBase) and a:IsA(resourceBase)
        local resourcePath="/Game/WorldObj/Items/Resources/"..class:sub(1,-3).."."..class
        local hostContents=contents.hostOnly(class)
        local changingContents=hostContents or class=="BP_Lantern_C" or class=="BP_Bucket_C"
            or class=="BP_Pan_C" or class:find("Shovel",1,true)~=nil
        return setmetatable({reference=_G.HydroActorReference(a),name=a:GetFName():ToString(),class=class,asset=asset,
            home=at(a),owner="-",ack=0,
            resource=resource,isCart=anchors.isCart(class),hostContents=hostContents,changingContents=changingContents,
            wireAsset=resource and asset==resourcePath and "R" or asset},recordFields)
    end
    local function updateProxy(rec)
        local proxy=rec.actor.ProxyItem
        local address=valid(proxy) and proxy:GetAddress() or nil
        if address~=rec.proxyAddress then
            if rec.proxyAddress and proxyOwners[rec.proxyAddress]==rec then proxyOwners[rec.proxyAddress]=nil end
            rec.proxyAddress=address
            if address then proxyOwners[address]=rec end
        end
    end
    local function register(id,r)
        r.address=r.actor:GetAddress()
        r.detachCargo=function() anchors.detachChildren(id) end
        tracked[id],byAddress[r.address]=r,id
        if r.resource then resourceCount=resourceCount+1 end
        craft.guard(r)
        fishing.register(r)
        logic.register(id,r)
        presentation.register(id,r)
        if machines and not r.resource and structures.isPlaced(r) then machines.guard(r.actor,r) end
        if seat=="B" then guestBuckets[id%auditTicks][id]=r end
        candidateByAddress[r.address]=nil
        priorRaw[r.name]=nil
        updateProxy(r)
        diagnosticsDirty=true
        return r
    end
    local function assign(r)
        nextId=nextId+1
        register(nextId,r)
        return nextId
    end
    local nullActor=StaticFindObject("/Script/Engine.Default__Actor").Owner
    local function retiring(ctx)
        if not playing() then return end
        local addr=ctx:get():GetAddress()
        if _G.HydroForgetActor then _G.HydroForgetActor(addr) end
        local id=byAddress[addr]
        local rec=(id and tracked[id]) or candidateByAddress[addr] or pendingActors[addr]
        if not rec then return end
        if cargo then cargo.remove(rec) end
        anchors.forget(rec)
        craft.forget(addr)
        if rec.proxyAddress then proxyOwners[rec.proxyAddress]=nil end
        proxyOwners[addr],candidateByAddress[addr],byAddress[addr]=nil,nil,nil
        rec.actor=nullActor
        rec.forceSample,rec.staticPose,rec.restingPose=true,nil,nil
        rec.mirrorRow,rec.beltRow=nil,nil
    end
    RegisterHook("/Script/Engine.Actor:K2_DestroyActor",retiring)
    gameEvents.onDestroyed(retiring)
    local function discover(c,actors,first,last)
        if not valid(resourceBase) then resourceBase=FindObject("BlueprintGeneratedClass","BP_ParentResource_C") end
        if not valid(rawBase) then rawBase=FindObject("BlueprintGeneratedClass","BP_ParentRawResource_C") end
        local excluded={}
        for _,o in ipairs({c.Dummy,c["Game Character"].ProxyItem}) do
            if valid(o) then excluded[o:GetAddress()]=true end
        end
        for _,o in ipairs({c.CarryingItem,c.PlacingItem}) do
            local proxy=valid(o) and o.ProxyItem
            if valid(proxy) then excluded[proxy:GetAddress()]=true end
        end
        local world=c:GetWorld():GetAddress()
        for i=first,last do
            local a=actors[i]
            local address=valid(a) and a:GetAddress()
            if address and not byAddress[address] and not pendingActors[address] and not excluded[address]
                and not proxyOwners[address] and a.SpawnType==0 and a:GetFName():ToString():match("_C_%d+$")
                and valid(a:GetWorld()) and a:GetWorld():GetAddress()==world and not a:IsActorBeingDestroyed() then
                local m=a.RootComponent
                local resource=valid(resourceBase) and a:IsA(resourceBase)
                local stored=a.BeingStoredBy
                local parent=valid(stored) and stored:GetClass():GetFName():ToString()
                local inside=parent and anchors.supports(parent)
                local raw=seat=="B" and valid(rawBase) and a:IsA(rawBase)
                local actorName=raw and a:GetFName():ToString()
                if raw then
                    local seen=priorRaw[actorName] or {first=tick}
                    seen.last=tick
                    priorRaw[actorName]=seen
                end
                if raw and (not parent or inside) and actions.predictedResource(a,tick,priorRaw[actorName].first) then
                    candidateByAddress[address]=nil
                    priorRaw[actorName]=nil
                    a:K2_DestroyActor()
                elseif valid(m) and m:IsA(primitive) then
                    local rec=candidateByAddress[address]
                    if not rec or not valid(rec.actor) then rec=record(a) end
                    if inside or (parent and holders.isShelf(stored)) or (not a["PreventPickup?"] and not parent) or structures.isPlaced(rec) then
                        if seat=="A" then
                            assign(rec)
                        elseif candidateByAddress[address]~=rec then
                            rec.address=address
                            craft.guard(rec)
                            candidateByAddress[address]=rec
                            candidates[rec.class]=candidates[rec.class] or {}
                            table.insert(candidates[rec.class],rec)
                        end
                    else
                        candidateByAddress[address]=nil
                    end
                end
            end
        end
    end
    local function scan(c)
        local fresh,overflow
        if _G.HydroDrainNewActors then fresh,overflow=_G.HydroDrainNewActors("BP_ParentItem_C") end
        if tick>=nextCensus or overflow then
            -- Existing saves must bind all candidates before the first incoming snapshot.
            -- Subsequent reconciliation checks at most 24 existing actors per network tick.
            local live=FindAllOf("BP_ParentItem_C") or {}
            census={}
            if not initialized then
                discover(c,live,1,#live)
                initialized=true
            else
                for _,a in ipairs(live) do
                    if valid(a) and not byAddress[a:GetAddress()] then
                        census[#census+1]=_G.HydroActorReference(a)
                    end
                end
            end
            censusIndex=1
            nextCensus=tick+math.max(fresh and 503 or 35,math.ceil(#census/24)+1)
            for name,seen in pairs(priorRaw) do
                if seen.last<previousCensus then priorRaw[name]=nil end
            end
            previousCensus=tick
            for address,r in pairs(proxyOwners) do
                if not valid(r.actor) then proxyOwners[address]=nil else updateProxy(r) end
            end
            for _,pool in pairs(candidates) do
                for i=#pool,1,-1 do
                    local rec=pool[i]
                    if not valid(rec.actor) and candidateByAddress[rec.address]==rec then candidateByAddress[rec.address]=nil end
                    if candidateByAddress[rec.address]~=rec then table.remove(pool,i) end
                end
            end
        end
        if fresh and #fresh>0 then
            discover(c,fresh,1,#fresh)
        end
        if census then
            local last=math.min(censusIndex+23,#census)
            local batch={}
            for i=censusIndex,last do
                local a=census[i].actor
                if valid(a) then batch[#batch+1]=a end
            end
            discover(c,batch,1,#batch)
            censusIndex=last+1
            if censusIndex>#census then census=nil end
        end
    end
    local spawnTemplates={}
    local function spawn(c,class,home,parentClass,mirror,asset,pose,templateActor)
        if type(class)~="string" or #class>120 or not class:match("^BP_[%w_]+_C$") then return end
        local template=spawnTemplates[class]
        local source=templateActor or (template and template.parent==parentClass and template.ref.actor)
        local cls=valid(source) and source:GetClass() or nil
        if asset=="R" and parentClass=="BP_ParentItem_C" then
            asset="/Game/WorldObj/Items/Resources/"..class:sub(1,-3).."."..class
        end
        if not cls then
            cls=FindObject("BlueprintGeneratedClass",class)
            if not valid(cls) and type(asset)=="string" and #asset<=250 and asset:match("^/Game/WorldObj/Items/[%w_/+]+%.[%w_]+$")
                and asset:match("/([^/]+)$")==class:sub(1,-3).."."..class then
                cls=LoadAsset(asset)
            end
            local parent=FindObject("BlueprintGeneratedClass",parentClass)
            if not valid(cls) or not valid(parent) or not cls:IsChildOf(parent) then return end
        end
        local p=pose or home
        local a=c:GetWorld():SpawnActor(cls,{X=p[1],Y=p[2],Z=p[3]},{Pitch=p[4] or 0,Yaw=p[5] or 0,Roll=p[6] or 0})
        if not valid(a) then return end
        if mirror then a:ToggleSave(false) end
        local r=record(a)
        spawnTemplates[class]={parent=parentClass,ref=r.reference}
        r.home,r.spawned=home,true
        return r
    end
    local function bind(id,class,home,c,variant,asset,pose)
        local pool=candidates[class] or {}
        local best,index
        for i,rec in ipairs(pool) do
            local d=distance(rec.home,home)
            if (not best or d<best) and candidateByAddress[rec.address]==rec and valid(rec.actor) and not byAddress[rec.actor:GetAddress()]
                and not pendingActors[rec.actor:GetAddress()] and structures.variant(rec)==variant then
                best,index=d,i
                if d==0 then break end
            end
        end
        local rec
        if index and best<(structures.isBuild(pool[index]) and 40^2 or 500^2) then rec=table.remove(pool,index)
        else
            rec=spawn(c,class,home,"BP_ParentItem_C",true,asset,pose)
            if not rec then return end
            structures.applyVariant(rec,variant)
        end
        return register(id,rec)
    end
    local function fields(row)
        local parts={}
        for t in row:gmatch("%S+") do table.insert(parts,tonumber(t) or t) end
        return parts
    end
    local function getPose(f,i)
        local p={}
        for j=i,i+5 do
            if type(f[j])~="number" or math.abs(f[j])>1e8 then return end
            table.insert(p,f[j])
        end
        return p
    end
    local function parentId(rec)
        local a=structures.parent(rec)
        return valid(a) and byAddress[a:GetAddress()] or 0
    end
    -- A shop selection makes a separate unpaid actor. Creative build copies
    -- use the same acquisition queue, with no currency transaction.
    local function acquire(c,request,s,peer)
        local f=fields(request)
        local ticket,class,variant,home=f[1],f[2],f[3],getPose(f,4)
        if ticket~=s.acquireAck+1 then return end
        if not home or type(class)~="string" or not class:match("^BP_[%w_]+_C$") or type(variant)~="number" or variant%1~=0
            or variant< -1 or variant>255 then s.acquireAck=ticket; return end
        if class=="BP_BuildFunctionless_C" and (variant<0 or variant>=104) then s.acquireAck=ticket; return end
        local shop=f[11]=="shop"
        local stock
        if shop then
            -- Shop shelves contain display actors. Match the request to real stock
            -- in the host world and take its price and currency from that actor.
            if not valid(peer) or distance(position(peer),home)>600^2 then
                if tick>=s.shopRetryAt then s.acquireAck=ticket end
                return
            end
            local best=400^2
            local world=c:GetWorld():GetAddress()
            for _,a in ipairs(FindAllOf(class) or {}) do
                if valid(a) and a.SpawnType==1 and a:GetWorld():GetAddress()==world then
                    local r=record(a)
                    local dist=distance(r.home,home)
                    if dist<best and distance(r.home,position(peer))<=600^2 and structures.variant(r)==variant
                        and (class~="BP_MasterworkDesign_C" or contents.read(a,class)==f[12]) then
                        best,stock=dist,r
                    end
                end
            end
            if not stock then s.acquireAck=ticket; return end
        elseif not c["IsCreativeMode?"] then s.acquireAck=ticket; return end
        s.acquireAck=ticket
        s.acquireStage="spawn"
        local rec
        if shop then
            -- The validated native stock already supplies the exact class.
            -- Create the replica above the store's security box. Disabling
            -- collision inside that box can invoke the native theft handler.
            local p={home[1],home[2],home[3]+2500,home[4],home[5],home[6]}
            local ok,created=xpcall(spawn,function(err) return debug.traceback(tostring(err),2) end,
                c,class,home,"BP_ParentItem_C",false,stock.asset,p,stock.actor)
            if not ok or not created then
                publish("shop-error.txt","Could not create "..class.." from the host stock: "..tostring(created))
                return
            end
            rec=created
        else rec=spawn(c,class,home,"BP_ParentBuild_C",false,f[10]) end
        if not rec then return end
        s.acquireStage="variant"
        structures.applyVariant(rec,variant)
        if shop then
            local a=rec.actor
            s.acquireStage="payment"
            a["PaidFor?"]=false
            s.acquireStage="price"
            a.StoreSellPrice=stock.actor.StoreSellPrice
            s.acquireStage="currency"
            a.CurrencyType=stock.actor.CurrencyType
            if class=="BP_MasterworkDesign_C" then contents.apply(a,class,contents.read(stock.actor,class)) end
            s.acquireStage="save flag"
            a:ToggleSave(false)
            rec.shop,rec.shopPending=true,true
            s.acquireStage="collision"
            a:SetActorEnableCollision(false)
            s.acquireStage="physics"
            if not valid(a) or a:IsActorBeingDestroyed() or not valid(a.RootComponent) then
                publish("shop-error.txt","Unpaid replica was destroyed during initialization")
                return
            end
            physics(rec,false)
        else rec.actor:PaidForItem() end
        rec.ticket,rec.owner,rec.lastGuestTick,rec.lastGuestOwner=party and 0 or ticket,s.owner,tick,s.owner
        s.acquireStage="item registry"
        s.acquiredId=assign(rec)
        s.acquiredTicket=ticket
    end
    local hostSample,nextSample,lastHostHeld=0,0,nil
    local function handle(c,heldId,inbox,peer,s)
        local previousAck,previousAcquire=s.actions.ack,s.acquireAck
        if inbox then
            local command,request=inbox:match("^([^;]+);(.+)$")
            if request and s.pendingShop~=request then
                s.pendingShop,s.shopRetryAt=request,tick+48
            end
            local f=fields(command or inbox)
            local rec=tracked[f[2]]
            local p=getPose(f,4)
            if rec and valid(rec.actor) and p and type(f[1])=="number" and f[1]>(party and s.intentAck or rec.ack) then
                s.intentAck=f[1]
                if not party then rec.ack=f[1] end
                rec.forceSample=true
                rec.staticPose,rec.restingPose=nil,nil
                local available=heldId~=f[2] and (rec.owner=="-" or rec.owner==s.owner)
                    and not (structures.isPlaced(rec) and rec.actor["Locked?"])
                local origin,slot,target,destination
                if f[3]=="drop" then origin,slot,target,destination=holders.parseRelease(f) end
                local function quickDrop()
                    local stored=rec.actor.BeingStoredBy
                    if origin~=0 then
                        return tracked[origin] and holders.claimDrop(rec.actor,peer,tracked[origin].actor,slot,p)
                    end
                    -- A fast pickup/drop may reach the host in one mailbox frame.
                    -- Claim an unheld loose item only if both poses are in reach.
                    return valid(peer) and not valid(stored) and not structures.isPlaced(rec)
                        and distance(position(peer),p)<=600^2 and distance(position(peer),at(rec.actor))<=600^2
                end
                if available and f[3]=="hold" and (not holders.isShelf(rec.actor.BeingStoredBy) or holders.take(rec.actor,peer)) then
                    if valid(rec.actor.BeingStoredBy) then rec.actor:RemoveFromStorage() end
                    structures.apply(c,rec,false,p)
                    contents.applyCarry(rec.actor,rec.class,f[#f])
                    rec.owner=s.owner
                    rec.lastGuestTick,rec.lastGuestOwner=tick,s.owner
                    physics(rec,false)
                    rec.actor:SetActorEnableCollision(false)
                    place(rec,p)
                elseif available and f[3]=="place" and structures.isBuild(rec) and not rec.shopPending then
                    local parent=f[10]
                    if parent==0 or (tracked[parent] and valid(tracked[parent].actor) and structures.isPlaced(tracked[parent])) then
                        structures.apply(c,rec,true,p,tracked[parent])
                        rec.owner="-"
                    end
                elseif available and origin and f[3]=="drop" and (rec.owner==s.owner or
                    (rec.owner=="-" and quickDrop())) then
                    contents.applyCarry(rec.actor,rec.class,f[#f])
                    rec.owner="-"
                    if rec.shopPending then
                        rec.actor["PaidFor?"]=false
                        rec.shopPending=nil
                    end
                    rec.actor.RootComponent:SetMobility(2)
                    -- The held replica has collision disabled. Position it before
                    -- enabling native overlaps: a powered harvester can consume
                    -- this item synchronously inside SetActorEnableCollision.
                    if rec.isCart then rec.detachCargo() end
                    local shelf=tracked[target]
                    local mounted=shelf and holders.returnToShelf(rec.actor,peer,shelf.actor,destination)
                    if not mounted then
                        if valid(rec.actor:GetAttachParentActor()) then rec.actor:K2_DetachFromActor(1,1,1) end
                        place(rec,p)
                    end
                    if valid(rec.actor) then rec.actor:SetActorEnableCollision(true) end
                    local function released()
                        local a=rec.actor
                        return valid(a) and not a:IsActorBeingDestroyed() and not valid(a.BeingStoredBy) and valid(a.RootComponent)
                    end
                    if released() then rec.actor:TriggerPhysics(1.0) end
                    if released() then physics(rec,true) end
                    if released() then
                        local mesh=rec.actor.RootComponent
                        mesh:SetEnableGravity(true)
                        local speed=getPose(f,10)
                        if speed then
                            mesh:SetPhysicsLinearVelocity({X=speed[1],Y=speed[2],Z=speed[3]},false,none)
                            mesh:SetPhysicsAngularVelocityInDegrees({X=speed[4],Y=speed[5],Z=speed[6]},false,none)
                        end
                        mesh:WakeAllRigidBodies()
                        publish("last-release.txt","Requested "..poseString(p).." applied "..poseString(at(rec.actor)))
                    end
                    if rec.isCart then anchors.restoreCart(f[2]) end
                end
            end
        end
        if s.pendingShop then
            local ok,err=xpcall(acquire,function(problem) return debug.traceback(tostring(problem),2) end,
                c,s.pendingShop,s,peer)
            if not ok then publish("shop-error.txt",(s.acquireStage or "stock validation")..": "..tostring(err)) end
            if tonumber(s.pendingShop:match("^(%d+)"))==s.acquireAck then s.pendingShop=nil end
        end
        s.actions.host(heldId,tick,function(verb,id,toolId,station)
            if station then return stations.perform(verb,station,c,peer) end
            if verb=="catch_fish" then return fishing.perform(id,toolId,peer,heldId,tick,s.owner) end
            local status,product=craft.perform(verb,id,toolId,c,peer,heldId,tick,s.owner)
            if status=="applied" and valid(product) then
                -- DestroyActor can leave a readable UObject until GC. Commit
                -- the consumed gem's removal in the very same snapshot as its replacement.
                local consumed=tracked[toolId]
                if consumed then
                    if consumed.resource then resourceCount=resourceCount-1 end
                    tracked[toolId]=nil
                    byAddress[consumed.address]=nil
                    diagnosticsDirty=true
                end
                local outputId=byAddress[product:GetAddress()] or assign(record(product))
                tracked[outputId].replacesHeld=toolId
            end
            return status
        end,s.owner)
        return inbox~=nil or previousAck~=s.actions.ack or previousAcquire~=s.acquireAck
    end
    local function host(c,pawn,heldId,inbox,peer,cleared,ids)
        local needsReply=false
        if party then
            for _,id in ipairs(ids) do
                local s=sessions[id]
                local dirty=handle(c,heldId,party.take(id,"items.in"),party.pose(id),s)
                needsReply=needsReply or dirty or s.new
            end
        else needsReply=handle(c,heldId,inbox,peer,legacy) end
        local sampleTime=clock:GetRealTimeSeconds(c)
        local releasedId=lastHostHeld~=heldId and lastHostHeld or nil
        local mandatory=cleared or needsReply or heldId or releasedId
        lastHostHeld=heldId
        local busyWorld=nextId>900 or resourceCount>450
        if busyWorld and not mandatory and sampleTime<nextSample and nextSample-sampleTime<0.12 then return end
        nextSample=sampleTime+0.105
        hostSample=hostSample+1
        local location=position(pawn)
        local peerLocation=valid(peer) and position(peer)
        local otherLocations={}
        if party then
            for _,id in ipairs(ids) do
                if id~="2" then
                    local p=party.location(id)
                    if p then otherLocations[#otherLocations+1]={p.X,p.Y,p.Z} end
                end
            end
        end
        local function nearbyPlayer(p)
            if near(p,location) or near(p,peerLocation) then return true end
            for _,v in ipairs(otherLocations) do if near(p,v) then return true end end
            return false
        end
        local hasCargo,changed=false,cleared or false
        local storageFrames={}
        local resourcePhases=math.max(1,math.ceil(resourceCount/96))
        local auditPhase,staticPhase=hostSample%auditTicks,hostSample%staticAuditTicks
        local distantPhase=hostSample%distantAuditTicks
        for id,rec in pairs(tracked) do
            local quiet=not (cleared and rec.resource) and (rec.staticPose or rec.restingPose)
            -- Bound reflected engine reads when a farm produces hundreds of
            -- active bodies. New objects and both players' hands bypass the budget.
            local urgent=cleared or heldId==id or releasedId==id or rec.owner~="-" or rec.forceSample
            local phases = rec.resource and resourcePhases or 1
            if busyWorld and not rec.resource and not rec.staticPose and not rec.anchor and not rec.lastBeltPose then
                -- Spread reads of distant loose props across four updates.
                -- Hands, anchored cargo, shops and gameplay contents keep their normal cadence.
                phases = (rec.changingContents or rec.shop or nearbyPlayer(rec.samplePose or rec.home)) and 2 or 4
            end
            local defer=not urgent and rec.wireRow and id%phases~=hostSample%phases
            local shelfCached=not urgent and rec.mountedParent
                and auditPhase~=id%auditTicks and tracked[rec.mountedParent] and tracked[rec.mountedParent].staticPose
            rec.forceSample=nil
            local cached=quiet and not urgent and
                ((rec.staticPose and not rec.hostContents) or
                 (busyWorld and rec.restingPose and not rec.changingContents and not rec.shop) or
                 not nearbyPlayer(quiet))
            if cached and rec.staticPose then
                local parent=rec.hookParent~=0 and tracked[rec.hookParent]
                cached=staticPhase~=id%staticAuditTicks and (not parent or
                    (heldId~=rec.hookParent and parent.owner=="-" and parent.staticPose~=nil))
                if cached and auditPhase==id%auditTicks and
                    (not busyWorld or distantPhase==id%distantAuditTicks or nearbyPlayer(quiet)) then
                    -- Poll placed builds near either player on the usual cadence.
                    -- Distant builds in large saves need fewer out-of-band checks.
                    -- A pickup, release or explicit invalidation still bypasses this cache.
                    local a=rec.actor
                    cached=valid(a) and a["PlacedDown?"] and parentId(rec)==rec.hookParent
                    if cached then
                        local p=a:K2_GetActorLocation()
                        cached=p.X==quiet[1] and p.Y==quiet[2] and p.Z==quiet[3]
                    end
                end
            end
            if cached and rec.restingPose and not defer then
                -- Belts and storage can move sleeping bodies. Check them before
                -- reusing the snapshot, and stagger the full transform audits.
                local a=rec.actor
                local root=valid(a) and a.RootComponent
                cached=auditPhase~=id%auditTicks and valid(root) and a.ConveyorCount==0
                    and not valid(a.BeingStoredBy) and not root:IsAnyRigidBodyAwake()
            end
            if defer then
                if rec.lastBeltPose then hasCargo=true end
                if rec.beltPrefix and rec.samplePose then
                    local d=math.min(distance(rec.samplePose,location),peerLocation and distance(rec.samplePose,peerLocation) or math.huge)
                    for _,v in ipairs(otherLocations) do d=math.min(d,distance(rec.samplePose,v)) end
                    local period=d<500^2 and 1 or (d<1000^2 and 2 or 5)
                    if id%period==hostSample%period then
                        local a=rec.actor
                        if valid(a) and a.ConveyorCount>0 and not valid(a.BeingStoredBy) then
                            local v=a:K2_GetActorLocation()
                            local p=rec.samplePose
                            p[1],p[2],p[3]=v.X,v.Y,v.Z
                            rec.lastBeltPose=poseString(p)
                            rec.wireRow=rec.beltPrefix..rec.lastBeltPose..rec.beltSuffix..string.format(" %.4f",sampleTime)
                            changed=true
                        else
                            rec.forceSample=true
                        end
                    end
                end
            elseif not cached and not shelfCached then
                if valid(rec.actor) and not rec.actor:IsActorBeingDestroyed() and valid(rec.actor.RootComponent) then
                    if rec.owner~="-" and rec.owner~="A" and tick-(rec.lastGuestTick or tick)>40 then
                        rec.owner="-"
                        rec.actor:SetActorEnableCollision(true)
                        rec.actor:TriggerPhysics(1.0)
                    end
                    if heldId==id then rec.owner="A" elseif rec.owner=="A" then rec.owner="-" end
                    local p=at(rec.actor)
                    local stored=rec.actor.BeingStoredBy
                    local parent=valid(stored) and byAddress[stored:GetAddress()] or 0
                    rec.mountedParent=parent~=0 and holders.isShelf(stored) and parent or nil
                    if rec.mountedParent then rec.shelfAsset=rec.wireAsset end
                    local built=structures.isPlaced(rec)
                    rec.hookParent=parentId(rec)
                    local transform=poseString(p)
                    rec.samplePose=p
                    local onBelt=rec.owner=="-" and not valid(stored) and not built and rec.actor.ConveyorCount>0
                    if onBelt then
                        hasCargo=true
                        local moving=rec.lastBeltPose and transform~=rec.lastBeltPose
                        if rec.beltMoved and not moving then changed=true end
                        rec.lastBeltPose,rec.beltMoved=transform,moving
                    else
                        rec.lastBeltPose,rec.beltMoved=nil,nil
                    end
                    local anchor=not built and rec.owner=="-" and valid(stored) and
                        anchors.read(rec.actor,stored,parent,tracked[parent],p,storageFrames)
                    anchors.update(rec,anchor,heldId==id)
                    if rec.shopPending and rec.actor["PaidFor?"] then rec.actor["PaidFor?"]=false end
                    local shop=rec.shop and (rec.actor["PaidFor?"] and "P" or
                        string.format("U%d,%d",rec.actor.StoreSellPrice,rec.actor.CurrencyType))
                    local state=rec.recipe or contents.read(rec.actor,rec.class)
                    -- The native anvil assigns its ordered ingredient list before FinishSpawningActor.
                    if contents.crafted[rec.class] and state~="-" and state~="R" then rec.recipe=state end
                    local row=string.format("%d %s %.1f %.1f %.1f %s %d %s %s %.9g %d %d %d %d %d %s%s",
                        id,rec.class,rec.home[1],rec.home[2],rec.home[3],rec.owner,rec.ack,transform,state,
                        rec.resource and rec.actor.Weight or 0,parent,built and 1 or 0,
                        rec.mountedParent and holders.slot(rec.actor,stored) or rec.hookParent,
                        structures.variant(rec),rec.ticket or 0,(rec.resource or rec.hostContents or structures.isBuild(rec)) and rec.wireAsset or rec.shop and rec.wireAsset or rec.shelfAsset or "-",
                        onBelt and resourcePhases>1 and string.format(" 1 %d %.4f",rec.replacesHeld or 0,sampleTime) or
                        (not (anchor or shop) and rec.replacesHeld and ((onBelt and " 1 " or " 0 ")..rec.replacesHeld) or (onBelt and " 1" or "")))
                    if (anchor or shop) and not onBelt then
                        row=row..string.format(" 0 %d 0 %s %s",rec.replacesHeld or 0,anchor or "-",shop or "-")
                    end
                    local unchanged=row==rec.wireRow
                    if onBelt and rec.resource and resourcePhases>1 then
                        local first,last=row:find(transform,1,true)
                        rec.beltPrefix=row:sub(1,first-1)
                        rec.beltSuffix=row:sub(last+1):match("^(.*) %S+$")
                    else
                        rec.beltPrefix,rec.beltSuffix=nil,nil
                    end
                    if not unchanged then changed=true end
                    rec.restingPose=unchanged and not built and not onBelt and not valid(stored) and rec.owner=="-"
                        and not rec.actor.RootComponent:IsAnyRigidBodyAwake() and p or nil
                    rec.wireRow=row
                    rec.staticPose=built and p or nil
                else
                    if rec.resource then resourceCount=resourceCount-1 end
                    tracked[id]=nil
                    if byAddress[rec.address]==id then byAddress[rec.address]=nil end
                    changed=true
                    diagnosticsDirty=true
                end
            end
        end
        local header=actions.ack..";"..legacy.acquireAck..";"
        if changed or header~=previousHeader or (party and needsReply) or hostSample%15==1 then
            if changed or not previousBody then
                local rows={}
                for _,rec in pairs(tracked) do rows[#rows+1]=rec.wireRow end
                previousBody=table.concat(rows,";")
            end
            version=version+1
            local stamp=hasCargo and string.format("@%.4f;",clock:GetRealTimeSeconds(c)) or ""
            publish("items.out",tostring(version)..";"..header..stamp..previousBody)
            if party then
                for _,id in ipairs(ids) do
                    local s=sessions[id]
                    local prefix=string.format("%d;%d;%d;!%s,%d,%d,%d;",version,s.actions.ack,s.acquireAck,id,
                        s.intentAck,s.acquiredId or 0,s.acquiredTicket or 0)
                    party.publish(id,"items.out",prefix..stamp..previousBody)
                    s.new=false
                end
            end
            previousHeader=header
        end
    end
    local function queueRelease(id,r)
        intentVersion=intentVersion+1
        local seq=intentVersion
        local built=structures.isPlaced(r)
        local suffix=built and tostring(parentId(r)) or poseString(velocity(r.actor))
        if not built then
            local shelf=r.actor.BeingStoredBy
            local target=holders.isShelf(shelf) and byAddress[shelf:GetAddress()]
            suffix=suffix..holders.releaseFields(r.originShelf,r.originSlot,target,target and holders.slot(r.actor,shelf))
        end
        r.originShelf,r.originSlot=nil,nil
        local line=string.format("%d %d %s %s %s %s",seq,id,built and "place" or "drop",
            poseString(at(r.actor)),suffix,contents.readCarry(r.actor,r.class))
        releases[#releases+1]={id=id,seq=seq,line=line}
        r.releaseSeq=seq
    end
    local lastQuietRows,lastActionAck,lastAccepted
    local localOwner,localIntentAck,acquiredId,acquiredTicket
    local guestSample=0
    local function mirrorsStorage(r,resource)
        return r and valid(r.actor)
            and (r.isCart or (resource and (r.class=="BP_Pan_C" or r.class=="BP_Bucket_C")))
    end
    local function guest(c,pawn,heldId,inbox,h,skipSnapshot)
        if heldId and lastHeld~=heldId then
            local rec=tracked[heldId]
            rec.originShelf,rec.originSlot=rec.shelfId,rec.shelfSlot
        end
        if heldId then
            cargo.remove(tracked[heldId])
            anchors.update(tracked[heldId],nil,true)
        end
        if lastHeld and lastHeld~=heldId and valid(tracked[lastHeld] and tracked[lastHeld].actor) then
            queueRelease(lastHeld,tracked[lastHeld])
        end
        local waiting=acquisitions[1]
        local line=releases[1] and releases[1].line
        if heldId and not line then
            intentVersion=intentVersion+1
            local r=tracked[heldId]
            r.placedPose=nil
            r.mirrorRow=nil
            line=string.format("%d %d hold %s %s",intentVersion,heldId,poseString(at(r.actor)),contents.readCarry(r.actor,r.class))
        end
        lastHeld=heldId
        if waiting then
            local request=valid(waiting.actor) and waiting.request or (waiting.ticket.." cancel")
            line=(line or "-")..";"..request
        end
        if line then publish("items.out",line) end
        local location=position(pawn)
        local view=c:GetControlRotation()
        local pitch,yaw=math.rad(view.Pitch),math.rad(view.Yaw)
        cargo.viewer(location,{math.cos(pitch)*math.cos(yaw),math.cos(pitch)*math.sin(yaw),math.sin(pitch)})
        if skipSnapshot then return end
        guestSample=guestSample+1
        local serial,actionAck,accepted,rows,stamp,bodyStart
        if inbox then
            serial,actionAck,accepted,bodyStart=inbox:match("^(%d+);(%d+);(%d+);()")
            serial=tonumber(serial)
        end
        if not cleanup.allowSnapshot(serial) then return end
        local full=serial and serial>lastIncoming
        if full then
            lastIncoming=serial
            if inbox:byte(bodyStart)==33 then
                local id,intent,item,ticket,after=inbox:match("^!(%d+),(%d+),(%d+),(%d+);()",bodyStart)
                if not after then return end
                localOwner,localIntentAck="P"..id,tonumber(intent)
                acquiredId,acquiredTicket=tonumber(item),tonumber(ticket)
                bodyStart=after
            end
            actions.accept(tonumber(actionAck))
            if lastQuietRows and not heldId and not waiting and not releases[1]
                and actionAck==lastActionAck and accepted==lastAccepted
                and #inbox-bodyStart+1==#lastQuietRows and inbox:find(lastQuietRows,bodyStart,true)==bodyStart then
                full=false
            else
                if inbox:byte(bodyStart)==64 then -- optional @<cargo clock>;
                    local timestamp,after=inbox:match("^@([%d%.]+);()",bodyStart)
                    stamp=tonumber(timestamp)
                    if stamp then
                        cargo.clock(stamp,clock:GetRealTimeSeconds(c))
                        bodyStart=after
                    end
                end
                rows=inbox:sub(bodyStart)
            end
        end
        local phase=guestSample%auditTicks
        local bucket=guestBuckets[phase]
        local rowIterator=full and rows:gmatch("[^;]+")
        local cursor
        local present={}
        local attached={}
        local shelved={}
        local handoff
        local allQuiet=full and not stamp and not heldId and not waiting and not releases[1]
        while true do
            local row,id,existing
            if full then
                row=rowIterator()
                if not row then break end
                id=tonumber(row:match("^(%d+) "))
                existing=tracked[id]
            else
                -- Audit cached records directly. Rebuilding then splitting a
                -- text snapshot of this bucket would duplicate all of its rows.
                repeat
                    cursor,existing=next(bucket,cursor)
                until not existing or (existing.mirrorRow and cursor~=heldId and not existing.releaseSeq)
                if not existing then break end
                id,row=cursor,existing.mirrorRow
            end
            local audit=id%auditTicks==phase
            if existing and existing.resource and resourceCount>192 then audit=id%staticAuditTicks==guestSample%staticAuditTicks end
            if existing and existing.beltRow==row and stamp and heldId~=id and not existing.releaseSeq and not audit then
                present[id]=true
            elseif existing and existing.mirrorRow==row and existing.quietPose and heldId~=id
                and not existing.releaseSeq and not audit and
                (existing.placedPose or existing.shelfId or (existing.resource and resourceCount>192) or not near(existing.quietPose,location)) then
                present[id]=true
            else
                local cached=existing and existing.decodedRow==row
                local f=cached and existing.decodedFields or fields(row)
                local class,owner,ack=f[2],f[6],f[7]
                if owner==localOwner then owner="B" end
                ack=localIntentAck or ack
                local p=cached and existing.decodedPose or getPose(f,8)
                if id and p and type(class)=="string" and class:match("^BP_[%w_]+_C$") then
                    present[id]=true
                    local rec=tracked[id]
                    local beltOnly=rec and rec.beltRow and rec.resource and stamp and f[22]==1 and f[24] and heldId~=id
                        and not rec.releaseSeq and not audit and not waiting and f[6]=="-" and f[16]==0 and f[17]==0
                    if beltOnly then
                        local old=rec.decodedFields
                        for k=14,23 do if f[k]~=old[k] then beltOnly=false; break end end
                        beltOnly=beltOnly and f[7]==old[7]
                    end
                    if beltOnly then
                        rec.beltRow,rec.decodedRow,rec.decodedFields,rec.decodedPose=row,row,f,p
                        cargo.push(rec,p,f[24])
                    else
                        if rec and not valid(rec.actor) then
                            if rec.resource then resourceCount=resourceCount-1 end
                            lastQuietRows=nil
                            cargo.remove(rec)
                            if byAddress[rec.address]==id then byAddress[rec.address]=nil end
                            guestBuckets[id%auditTicks][id]=nil
                            tracked[id],rec=nil,nil
                            diagnosticsDirty=true
                        end
                        local ticket=localOwner and ((acquiredId==id and acquiredTicket) or 0) or f[20]
                        if not rec and waiting and waiting.ticket==ticket and valid(waiting.actor) and waiting.class==class then
                            rec=register(id,waiting)
                            if valid(h) and h:GetAddress()==rec.address then
                                heldId,lastHeld=id,id
                            else
                                queueRelease(id,rec)
                            end
                        end
                        rec=rec or bind(id,class,{f[3],f[4],f[5]},c,f[19],f[21],p)
                        if rec and valid(rec.actor) then
                            rec.decodedRow,rec.decodedFields,rec.decodedPose=row,f,p
                            rec.owner=owner
                            anchors.update(rec,f[25],heldId==id or owner~="-")
                            if type(f[26])=="string" then
                                local price,currency=f[26]:match("^U(%d+),(%d+)$")
                                if price then
                                    rec.actor["PaidFor?"]=false
                                    rec.actor.StoreSellPrice=tonumber(price)
                                    rec.actor.CurrencyType=tonumber(currency)
                                elseif f[26]=="P" and not rec.actor["PaidFor?"] then
                                    rec.actor:PaidForItem()
                                    rec.actor:ToggleSave(false)
                                end
                            end
                            if heldId and f[23]==heldId and owner=="-" then handoff=rec.actor end
                            rec.mirrorRow=nil
                            local onBelt=stamp and f[22]==1 and owner=="-" and f[16]==0 and f[17]==0 and heldId~=id and not rec.releaseSeq
                            rec.beltRow=onBelt and f[24] and row or nil
                            if onBelt or rec.savedBeltOverlap~=nil then beltOverlap(rec,onBelt) end
                            if not onBelt then cargo.remove(rec) end
                            if rec.releaseSeq and ack>=rec.releaseSeq then rec.releaseSeq=nil end
                            local first=releases[1]
                            if first and first.id==id and ack>=first.seq then table.remove(releases,1) end
                            if heldId==id and owner~="-" and owner~="B" then c:DropItem({}) end
                            local authoritative=contents.hostOnly(class)
                            if authoritative and rec.recipe~=f[14] then
                                local applied=contents.apply(rec.actor,class,f[14])
                                if applied and contents.crafted[class] then rec.recipe=f[14] end
                            end
                            if rec.resource and type(f[15])=="number" and f[15]>=0 and f[15]<=3.40282347e38 then
                                local current=rec.actor.Weight
                                if current~=f[15] and (f[15]~=rec.wireWeight or current~=rec.appliedWeight) then
                                    rec.actor.Weight=f[15]
                                    rec.actor:SetResourceSize()
                                    rec.wireWeight,rec.appliedWeight=f[15],rec.actor.Weight
                                end
                            end
                            if heldId~=id and not rec.releaseSeq then
                                local onShelf=f[17]==0 and f[16]~=0 and f[18]>0
                                if rec.shelfId and (not onShelf or rec.shelfId~=f[16] or rec.shelfSlot~=f[18]) then
                                    holders.detach(rec.actor)
                                end
                                rec.shelfId=onShelf and f[16] or nil
                                rec.shelfSlot=onShelf and f[18] or nil
                                if onShelf then
                                    shelved[#shelved+1]={rec=rec,row=row}
                                elseif f[17]==1 and f[18]~=0 then
                                    attached[#attached+1]={rec=rec,p=p,parent=f[18],row=row}
                                elseif not structures.apply(c,rec,f[17]==1,p) then
                                    if not onBelt or not rec.wasBelt or id%auditTicks==phase then
                                        physics(rec,false)
                                        rec.actor:SetActorEnableCollision(owner=="-")
                                    end
                                    if onBelt then cargo.push(rec,p,f[24] or stamp)
                                    elseif not rec.anchor then place(rec,p) end
                                end
                                if not authoritative and not actions.pending(id) then
                                    contents.apply(rec.actor,rec.class,f[14])
                                    rec.observed=contents.read(rec.actor,rec.class)
                                end
                                rec.parent=f[16]
                                if owner=="-" and not onBelt and not actions.pending(id) then
                                    rec.quietPose=p
                                    if not onShelf and (f[17]~=1 or f[18]==0) then rec.mirrorRow=row end
                                end
                            end
                            rec.wasBelt=onBelt
                            if machines and f[17]==1 and rec.machineState~=false then machines.guard(rec.actor,rec) end
                        else
                            allQuiet=false
                            lastQuietRows=nil
                        end
                    end
                end
            end
        end
        for _,hook in ipairs(attached) do
            local parent=tracked[hook.parent]
            if parent and valid(parent.actor) and structures.isPlaced(parent) then
                structures.apply(c,hook.rec,true,hook.p,parent)
                hook.rec.mirrorRow=hook.row
            end
        end
        for _,entry in ipairs(shelved) do
            local rec=entry.rec
            local parent=tracked[rec.shelfId]
            if parent and valid(rec.actor) and valid(parent.actor) and holders.attach(rec.actor,parent.actor,rec.shelfSlot) then
                rec.mirrorRow=entry.row
            end
        end
        if full and waiting and tonumber(accepted)>=waiting.ticket then
            pendingActors[waiting.address]=nil
            table.remove(acquisitions,1)
        end
        -- A native grind exchanges the gem in the user's hand. Resolve both
        -- actors from the same host snapshot before destroying the consumed one.
        if full and heldId and not present[heldId] and valid(h) and valid(c.CarryingItem)
            and c.CarryingItem:GetAddress()==h:GetAddress() then
            -- This item was consumed. A physical DropItem can be denied by an
            -- obstruction or deliver the obsolete item to an NPC under the cursor.
            local empty=StaticFindObject("/Script/Engine.Default__Actor").Owner
            StaticFindObject("/Script/Engine.Default__KismetSystemLibrary"):K2_ClearTimer(c,"PickupLerpTimer")
            h:ToggleProxyItem(false)
            c.CarryingItem=empty
            c:HudAlertDropped()
            pawn:ToggleDropDecal(empty)
            if valid(handoff) then c:PickUpItem(handoff) end
        end
        for id,rec in pairs(full and tracked or bucket) do
            if present[id] and not rec.mirrorRow then allQuiet=false end
            if present[id] and rec.parent~=rec.appliedParent and valid(rec.actor) then
                local old,new=tracked[rec.appliedParent],tracked[rec.parent]
                if mirrorsStorage(old,rec.resource) then old.actor.AC_Storage:RemoveItemFromStorage(rec.actor) end
                if mirrorsStorage(new,rec.resource) then
                    local storage=rec.actor.BeingStoredBy
                    if not valid(storage) or storage:GetAddress()~=new.address then
                        new.actor.AC_Storage:AddItemToStorage(rec.actor)
                    end
                end
                rec.appliedParent=rec.parent
            end
            if full and not present[id] then
                anchors.update(rec,nil,false)
                if rec.resource then resourceCount=resourceCount-1 end
                cargo.remove(rec)
                if byAddress[rec.address]==id then byAddress[rec.address]=nil end
                if valid(rec.actor) then
                    rec.actor:K2_DestroyActor()
                end
                tracked[id]=nil
                guestBuckets[id%auditTicks][id]=nil
                diagnosticsDirty=true
            end
        end
        while full and releases[1] and not present[releases[1].id] do table.remove(releases,1) end
        if full then
            lastQuietRows=allQuiet and rows or nil
            lastActionAck,lastAccepted=actionAck,accepted
        end
    end
    local deniedHeld
    local function observeAcquisition(c,h)
        if not valid(h) then deniedHeld=nil; return end
        local address=h:GetAddress()
        if lastIncoming<0 or byAddress[address] or pendingActors[address]
            or deniedHeld==address or h.SpawnType~=0 then return end
        local r=record(h)
        local shop=not h["PaidFor?"]
        if not shop and (not c["IsCreativeMode?"] or not structures.isBuild(r)) then return end
        acquireSerial=acquireSerial+1
        r.address,r.ticket=address,acquireSerial
        local design=r.class=="BP_MasterworkDesign_C" and " "..contents.read(h,r.class) or ""
        r.request=string.format("%d %s %d %s %s%s%s",r.ticket,r.class,structures.variant(r),poseString(r.home),r.asset,shop and " shop" or "",design)
        acquisitions[#acquisitions+1]=r
        pendingActors[address]=r
        deniedHeld=address -- Do not reissue a refused request while still holding it.
    end
    local lastSnapshotTime
    return function(c,pawn,peer)
        tick=tick+1
        if not cleanup then cleanup=dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/Cleanup.lua")(seat,take,publish,playing) end
        local ids=party and syncSessions()
        local cleared=false
        if party then
            for _,id in ipairs(ids) do
                if sessions[id].cleanup.tick(c,version) then cleared=true end
            end
        else cleared=cleanup.tick(c,version) end
        perf.calls=tick
        fishing.tick()
        stations.tick(c)
        if seat=="B" then craft.tick(c) end
        local h=c.CarryingItem
        if not valid(h) then h=c.PlacingItem end
        if seat=="B" then actions.observe(valid(h) and byAddress[h:GetAddress()] or nil,tick) end
        local scanStarted=os.clock()
        scan(c)
        logic.tick(c,peer)
        presentation.tick()
        perf.scan=perf.scan+os.clock()-scanStarted
        if valid(h) and seat=="A" and h.SpawnType==0 and not byAddress[h:GetAddress()] then
            local rec=record(h)
            rec.shop=not h["PaidFor?"]
            assign(rec)
        elseif seat=="B" then observeAcquisition(c,h) end
        local held=valid(h) and byAddress[h:GetAddress()] or nil
        if held then
            local rec=tracked[held]
            updateProxy(rec)
            if cargo and rec.savedBeltOverlap~=nil then
                cargo.remove(rec)
                rec.beltRow,rec.wasBelt=nil,nil
                beltOverlap(rec,false)
            end
        end
        local action=take("item-test.request")
        local classes={pickup="BP_ShovelT1_C",bucket="BP_Bucket_C",pan="BP_Pan_C",brush="BP_Brush_C"}
        if action and classes[action] and not held then
            for _,r in pairs(tracked) do
                if r.class==classes[action] and valid(r.actor) then c:PickUpItem(r.actor); break end
            end
        elseif action=="near-pan" or action=="near-bucket" or action=="use-pan" or action=="use-bucket" then
            local target=action:match("pan$") and "BP_Pan_C" or "BP_Bucket_C"
            for _,r in pairs(tracked) do
                if r.class==target and valid(r.actor) then
                    local p=r.actor:K2_GetActorLocation()
                    if action:match("^near") then
                        pawn:K2_TeleportTo({X=p.X-110,Y=p.Y,Z=p.Z+100},{Pitch=0,Yaw=0,Roll=0})
                        c:SetControlRotation({Pitch=-35,Yaw=0,Roll=0})
                    elseif held then h:LMBDownWhileCarrying(c,r.actor,{X=p.X,Y=p.Y,Z=p.Z},{}) end
                    break
                end
            end
        elseif action=="load-shovel" and held and tracked[held].class:find("Shovel") then h:SetDirt(true,5,0)
        elseif action=="fill" and held and (tracked[held].class=="BP_Bucket_C" or tracked[held].class=="BP_Pan_C") then h:InLiquid(true,h.RootComponent,1)
        elseif action=="empty" and held and tracked[held].class=="BP_Bucket_C" then h:EmptyLiquid()
        elseif action=="use" and held then h:LMBDownWhileCarrying(c,c.LastThingLookingAt,c.CrosshairTraceHit.ImpactPoint,{})
        elseif action=="drop" and held then
            local result={}
            c:DropItem(result)
            publish("drop-result.txt",tostring(result.TrueDrop).." carrying="..tostring(c.CarryingItem:GetFullName()))
        elseif action=="prepare" then
            for _,rec in pairs(tracked) do
                if rec.class=="BP_ShovelT1_C" and valid(rec.actor) then
                    local pos=rec.actor:K2_GetActorLocation()
                    pawn:K2_SetActorLocation({X=pos.X-140,Y=pos.Y,Z=pos.Z+140},false,{},true)
                    c:SetControlRotation({Pitch=-30,Yaw=0,Roll=0})
                    break
                end
            end
        elseif action=="place" and held then c:PlaceDownItem()
        elseif action=="face-away" then c:SetControlRotation({Pitch=-20,Yaw=90,Roll=0})
        elseif action=="spawn" and seat=="A" then
            local template=FindFirstOf("BP_ShovelT1_C")
            local p=pawn:K2_GetActorLocation()
            c:GetWorld():SpawnActor(template:GetClass(),{X=p.X+260,Y=p.Y+200,Z=p.Z},{Pitch=15,Yaw=30,Roll=45})
        end
        local skipSnapshot=false
        if seat=="B" and resourceCount>450 and not held and not lastHeld and not releases[1] and not acquisitions[1] then
            local now=clock:GetRealTimeSeconds(c)
            skipSnapshot=lastSnapshotTime and now>=lastSnapshotTime and now-lastSnapshotTime<0.12
            if not skipSnapshot then lastSnapshotTime=now end
        end
        local inbox
        if not skipSnapshot and not party then inbox=take("items.in") end
        local started=os.clock()
        if seat=="A" then host(c,pawn,held,inbox,peer,cleared,ids) else guest(c,pawn,held,inbox,h,skipSnapshot) end
        perf.snapshot=perf.snapshot+os.clock()-started
        if cargo and take("cargo-motion.request") then publish("cargo-motion.txt",cargo.stats()) end
        if tick%(resourceCount>300 and 32 or 8)==0 then
            started=os.clock()
            local stateChanged,entitiesChanged=diagnosticsDirty,diagnosticsDirty
            diagnosticsDirty=false
            for id,r in pairs(tracked) do
                local owner=held==id and "held" or r.owner
                -- A record's wire row includes position, contents, weight and
                -- storage. Reuse unchanged diagnostic lines between snapshots.
                local key=r.wireRow or r.decodedRow
                if not key or key~=r.reportKey or owner~=r.reportOwner then
                    local built=r.staticPose or r.placedPose
                    local quiet=built or r.restingPose or (r.mirrorRow and r.quietPose) or r.samplePose or r.decodedPose
                    local line,entity
                    if (quiet and not r.resource) or valid(r.actor) then
                        local label=held==id and seat or r.owner
                        if label=="P2" and party then label="B" end
                        entity=id.." "..r.name.." "..label
                        local state=built and "-" or contents.read(r.actor,r.class)
                        if r.resource then
                            local storage=r.actor.BeingStoredBy
                            state=state.." weight="..tostring(r.actor.Weight).." storage="..(valid(storage) and storage:GetFullName() or "None")
                        end
                        line=string.format("%d %s %s %s %s",id,r.class,owner,poseString(quiet or at(r.actor)),state)
                    end
                    if entity~=r.entityLine then entitiesChanged=true end
                    if line~=r.reportLine then stateChanged=true end
                    r.reportKey,r.reportOwner,r.entityLine,r.reportLine=key,owner,entity,line
                end
            end
            if entitiesChanged or stateChanged then
                local report,entities={},{}
                for _,r in pairs(tracked) do
                    if entitiesChanged then entities[#entities+1]=r.entityLine end
                    if stateChanged then report[#report+1]=r.reportLine end
                end
                if stateChanged then publish("item-state.txt",table.concat(report,"\n")) end
                if entitiesChanged then publish("entities.txt",table.concat(entities,"\n")) end
            end
            perf.diagnostics=perf.diagnostics+os.clock()-started
            if take("shovel-info.request") then
                local info={}
                for _,a in ipairs(FindAllOf("BP_ShovelT1_C") or {}) do
                    if valid(a) then table.insert(info,string.format("%s type=%s proxy=%s carrier=%s paid=%s sim=%s attached=%s",
                        a:GetFullName(),tostring(a.SpawnType),tostring(a.ProxyItem:GetFullName()),tostring(a.BeingCarriedBy:GetFullName()),
                        tostring(a["PaidFor?"]),tostring(a.RootComponent:IsSimulatingPhysics(none)),tostring(a:GetAttachParentActor():GetFullName()))) end
                end
                publish("shovel-info.txt",table.concat(info,"\n"))
            end
        end
        local current={}
        for id,r in pairs(tracked) do
            if r.owner~="-" and r.owner~=seat and held~=id and valid(r.actor) then current[r.owner]=r end
        end
        heldByOwner=current
        return current[seat=="B" and "A" or party and "P2" or "B"]
    end,function(c)
        logic.release()
        presentation.release()
        craft.release()
        stations.release()
        fishing.release()
        if cargo then cargo.clear() end
        anchors.release()
        census,candidates,candidateByAddress,priorRaw,proxyOwners=nil,{},{},{},{}
        guestBuckets={}
        for _,r in pairs(tracked) do
            if machines and r.machineState and valid(r.actor) then machines.restore(r.actor,r) end
            if r.savedBeltOverlap~=nil and valid(r.actor) and valid(r.actor.RootComponent) then beltOverlap(r,false) end
            if valid(r.actor) and not structures.isPlaced(r) and r.originalPhysics~=nil and not valid(r.actor.BeingCarriedBy)
                and not valid(r.actor.BeingStoredBy) then
                r.actor:SetActorEnableCollision(true)
                if r.originalPhysics or r.owner~="-" then r.actor:TriggerPhysics(1.0) end
            end
        end
    end,function(now)
        if cargo then cargo.render(now) end
        anchors.render()
    end,function(id)
        return heldByOwner[tostring(id)=="1" and "A" or "P"..id]
    end
end







