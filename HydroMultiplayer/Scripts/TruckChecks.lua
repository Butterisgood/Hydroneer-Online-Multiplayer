-- Fixed game-thread probes for the two managed starter-truck sessions.
local function valid(o) return o and o:IsValid() end
local function name(o) return valid(o) and o:GetFName():ToString() or "-" end
local function xyz(v) return string.format("%.1f,%.1f,%.1f",v.X,v.Y,v.Z) end
local function rot(r) return string.format("%.2f,%.2f,%.2f",r.Pitch,r.Yaw,r.Roll) end
local function saleCoins(board)
    local result={}
    local p=board.CashSpawn:K2_GetComponentLocation()
    for _,coin in ipairs(FindAllOf("BP_Coin_C") or {}) do
        if valid(coin) and coin:GetWorld():GetAddress()==board:GetWorld():GetAddress() then
            local q=coin:K2_GetActorLocation()
            if (p.X-q.X)^2+(p.Y-q.Y)^2+(p.Z-q.Z)^2<250^2 then result[coin:GetAddress()]=coin end
        end
    end
    return result
end
local function traceRun(c,v,mode)
    local game=StaticFindObject("/Script/Engine.Default__GameplayStatics")
    local sys=StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
    local s=_G.HydroBedTrace
    if not s then
        s={}
        _G.HydroBedTrace=s
        RegisterHook("/Script/Engine.Actor:FlushNetDormancy",function(ctx)
            if not s.id or ctx:get():GetAddress()~=s.id then return end
            local now=game:GetRealTimeSeconds(s.actor)
            local elapsed=now-s.start
            if elapsed>4 or not valid(s.v) or not valid(s.c) then
                s.id=nil
                sys:K2_ClearTimer(s.actor,"FlushNetDormancy")
                s.actor:K2_DestroyActor()
                local f=assert(io.open(os.getenv("HYDRONEER_DIAGNOSTICS_DIR").."/truck-trace.txt","w"))
                f:write(table.concat(s.rows,"\n")); f:close()
                return
            end
            if s.mode=="drive" and elapsed<2 and s.c.Pawn:GetAddress()==s.v:GetAddress() then
                s.v:Accelerate(1)
                -- The unfocused test window receives a zero keyboard axis each
                -- frame. Exercise the truck's actual four tire forces with the
                -- held throttle before that next input event arrives.
                s.v:UpdateEngineSpeed()
                for i=0,3 do
                    s.v:GetTireForce(i)
                    s.v:ApplyTireForce(i)
                end
                s.v:Accelerate(0)
            end
            if now>=s.sample then
                s.sample=now+0.004
                local a=s.c["Game Character"]
                local p,q=s.v:K2_GetActorLocation(),a:K2_GetActorLocation()
                local vel=a:GetVelocity()
                s.rows[#s.rows+1]=string.format("%.4f %s %s %s",elapsed,xyz(p),xyz(q),xyz(vel))
            end
        end)
    end
    assert(not s.id,"A truck trace is already running")
    s.c,s.v,s.mode,s.rows=c,v,mode,{}
    if mode=="coast" or mode=="reverse" then
        local f=v:GetActorForwardVector()
        local speed=mode=="reverse" and -650 or 650
        v.Body:SetPhysicsLinearVelocity({X=f.X*speed,Y=f.Y*speed,Z=0},false,FName("None"))
    end
    s.actor=c:GetWorld():SpawnActor(StaticFindObject("/Script/Engine.Actor"),{X=0,Y=0,Z=0},{Pitch=0,Yaw=0,Roll=0})
    s.actor:SetActorEnableCollision(false)
    s.id,s.start,s.sample=s.actor:GetAddress(),game:GetRealTimeSeconds(c),0
    sys:K2_SetTimer(s.actor,"FlushNetDormancy",0.016,true,0,0)
end
return function(op,c)
    if op:match("^market") then
        local m=dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/Market.lua")
        local state=StaticFindObject("/Script/Engine.Default__GameplayStatics"):GetGameState(c)
        local all=m.prices(state)
        if op=="market-mark" then _G.HydroMarketFixture=all
        elseif op=="market-jewelry" then
            assert(os.getenv("HYDRONEER_PLAY_SEAT")=="A" and _G.HydroMarketFixture)
            for _,b in ipairs(m.boards(c)) do
                b.StockClass:ForEach(function(_,ref)
                    if name(ref:get())=="BP_CraftedRing_C" then m.apply(state,{[b.StockSaleType]=120}) end
                end)
            end
        elseif op=="market-roll" then
            assert(os.getenv("HYDRONEER_PLAY_SEAT")=="A" and _G.HydroMarketFixture)
            state:ChangeStockPrices()
        elseif op=="market-restore" then
            assert(os.getenv("HYDRONEER_PLAY_SEAT")=="A" and _G.HydroMarketFixture)
            m.apply(state,_G.HydroMarketFixture)
        elseif op=="market-basket" then
            assert(os.getenv("HYDRONEER_PLAY_SEAT")=="B","Guest test only")
            local b=m.boards(c)[1]
            assert(valid(b) and #b.ItemsToSell==0 and not valid(_G.HydroStockFixture),"An empty test board is required")
            local cls=b.StockClass[1]
            local p=b.SellBox:K2_GetComponentLocation()
            local item=c:GetWorld():SpawnActor(cls,{X=p.X,Y=p.Y,Z=p.Z},{Pitch=0,Yaw=0,Roll=0})
            assert(valid(item),"No fixture")
            _G.HydroStockFixture=item
            _G.HydroStockBoard=b
            item:ToggleSave(false)
            item.SpawnType=2
            item.RootComponent:SetSimulatePhysics(false)
            item.Weight=2
            item:SetResourceSize()
            b:HandleBeginOverlap(item)
            b:UpdateSalePrice()
        elseif op=="market-sell" then
            local b=_G.HydroStockBoard
            assert(valid(b) and #b.ItemsToSell==1 and valid(_G.HydroStockFixture) and
                b.ItemsToSell[1]:GetAddress()==_G.HydroStockFixture:GetAddress() and b.TotalSalePrice>0,"Fixture must be the only quoted resource")
            local before,price=saleCoins(b),b.TotalSalePrice
            b:OverrideMouseClicked(b.Button,c)
            for id,coin in pairs(saleCoins(b)) do
                if not before[id] and coin.Amount==price then _G.HydroStockTestCoin=coin; break end
            end
        elseif op=="market-clear" then
            local i=_G.HydroStockFixture
            if valid(i) then i:K2_DestroyActor() end
            _G.HydroStockFixture=nil
            local coin=_G.HydroStockTestCoin
            if valid(coin) and not valid(coin.BeingCarriedBy) then coin:K2_DestroyActor() end
            _G.HydroStockTestCoin=nil
        elseif op~="market" then error("Unknown market test") end
        local rows={"stocks "..m.encode(m.prices(state))}
        for _,b in ipairs(m.boards(c)) do
            local quote={}
            b:FindStockMultiplyer(quote)
            rows[#rows+1]=string.format("%s quote=%.5f sign=%s basket=%d",m.boardId(b),quote.Percenti,b.Percent.Text:ToString(),b.TotalSalePrice)
        end
        table.sort(rows)
        return table.concat(rows,"\n")
    end
    local char=c["Game Character"]
    local rows={"pawn="..name(c.Pawn).." character="..name(char).." vehicle="..name(c.CurrentVehicle)}
    local truck,dist
    local p=c.Pawn:K2_GetActorLocation()
    for _,v in ipairs(FindAllOf("BP_HydroTruck_C") or {}) do
        if valid(v) and v:GetWorld():GetAddress()==c:GetWorld():GetAddress() and v:GetClass():GetFName():ToString()=="BP_HydroTruck_C" then
            local q=v:K2_GetActorLocation()
            local d=(q.X-p.X)^2+(q.Y-p.Y)^2+(q.Z-p.Z)^2
            if not dist or d<dist then truck,dist=v,d end
            rows[#rows+1]=string.format("%s pos=%s rot=%s body=%s root=%s sim=%s locked=%s fuel=%.2f ignition=%s speed=%s",name(v),xyz(q),rot(v:K2_GetActorRotation()),name(v.Body),name(v.RootComponent),tostring(v.Body:IsSimulatingPhysics(FName("None"))),tostring(v.bLocked),v.Fuel,tostring(v.bIgnition),xyz(v.Body:GetPhysicsLinearVelocity(FName("None"))))
        end
    end
    for _,a in ipairs(FindAllOf("BP_Character_HydroGuy_C") or {}) do
        if valid(a) and a:GetWorld():GetAddress()==c:GetWorld():GetAddress() then
            local anim=a.Mesh:GetAnimInstance()
            rows[#rows+1]=string.format("%s controller=%s pos=%s rel=%s relrot=%s attach=%s socket=%s crouch=%s animcrouch=%s height=%.1f meshZ=%.1f driving=%s IK=%s pose=%s type=%s vel=%s",name(a),name(a.Controller),xyz(a:K2_GetActorLocation()),xyz(a.RootComponent.RelativeLocation),rot(a.RootComponent.RelativeRotation),name(a.RootComponent:GetAttachParent()),a.RootComponent:GetAttachSocketName():ToString(),tostring(a.bIsCrouched),tostring(anim["isCrouched?"]),a.CapsuleComponent:GetScaledCapsuleHalfHeight(),a.Mesh.RelativeLocation.Z,tostring(a["InVehicle?"]),tostring(a["UseVehicleHandIK?"]),tostring(anim["HasVehiclePose?"]),tostring(anim.VehicleType),xyz(a:GetVelocity()))
        end
    end
    if op=="wheels" then
        local b={}
        dofile(os.getenv("HYDRONEER_MOD_SCRIPTS").."/TruckWheels.lua").capture(truck,b)
        local t=StaticFindObject("/Script/Engine.Default__GameplayStatics"):GetRealTimeSeconds(c)
        return string.format("t=%.3f steer=%.2f frontYaw=%.2f,%.2f spinFL_FR_BL_BR=%.2f,%.2f,%.2f,%.2f height=%.2f,%.2f,%.2f,%.2f",
            t,truck.SteeringAngle,truck.TraceFL.RelativeRotation.Yaw,truck.TraceFR.RelativeRotation.Yaw,
            b[18],b[19],b[20],b[21],b[22],b[23],b[24],b[25])
    elseif op=="seat" then
        local can={}
        truck["CanEnter?"](truck,can)
        local base=char.CharacterMovement:GetMovementBase()
        rows[#rows+1]="seatFree="..tostring(can.Result).." highlightable="..tostring(truck.bCanHighlight).." outline="..tostring(truck.Body.bRenderCustomDepth).." hint="..tostring(c.HUD.VehicleTipBox:GetVisibility()).." looking="..name(c.LastThingLookingAt).." based="..name(base).." owner="..(valid(base) and name(base:GetOwner()) or "-")
        rows[#rows+1]="bed="..xyz(truck.StorageBox:K2_GetComponentLocation()).." extent="..xyz(truck.StorageBox:GetScaledBoxExtent())
    elseif op=="look" then
        c:SetControlRotation({Pitch=-70,Yaw=truck:K2_GetActorRotation().Yaw,Roll=0})
        c:HighlightObject(truck)
    elseif op=="board" then
        assert(valid(truck) and not valid(c.CurrentVehicle),"Leave the cab first")
        local q=truck.StorageBox:K2_GetComponentLocation()
        char:K2_TeleportTo({X=q.X,Y=q.Y,Z=q.Z+130},{Pitch=0,Yaw=truck:K2_GetActorRotation().Yaw,Roll=0})
    elseif op=="drive" or op=="trace" or op=="coast" or op=="reverse" then
        assert(valid(truck) and (op=="trace" or c.Pawn:GetAddress()==truck:GetAddress()),"Enter the starter truck first")
        traceRun(c,truck,op)
    elseif op=="ahead" then
        assert(valid(truck) and valid(char) and not valid(c.CurrentVehicle),"Leave the truck first")
        local q=truck:K2_GetActorLocation()
        local f=truck:GetActorForwardVector()
        char:K2_TeleportTo({X=q.X+f.X*385,Y=q.Y+f.Y*385,Z=q.Z+100},{Pitch=0,Yaw=truck:K2_GetActorRotation().Yaw+180,Roll=0})
    elseif op=="enter" then
        assert(valid(truck) and valid(char) and not valid(c.CurrentVehicle) and not truck.bLocked,"Truck unavailable")
        c:EnterNewVehicle(truck)
    elseif op=="exit" then
        if valid(c.CurrentVehicle) then c:ExitVehicle(c.CurrentVehicle) end
    elseif op=="crouch" then char:Crouch(false)
    elseif op=="stand" then char:UnCrouch(false)
    elseif op~="inspect" then error("Unknown truck check") end
    return table.concat(rows,"\n")
end
