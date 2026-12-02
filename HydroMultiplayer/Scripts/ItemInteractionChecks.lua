-- Use only in disposable playtests. Inspect native state rather than the wire row.
return function(op,c)
    local function valid(a) return a and a:IsValid() and not a:IsActorBeingDestroyed() end
    local function near(a,b,range)
        local p,q=a:K2_GetActorLocation(),b:K2_GetActorLocation()
        return (p.X-q.X)^2+(p.Y-q.Y)^2+(p.Z-q.Z)^2<=range^2
    end
    local function isHost()
        local seat=os.getenv("HYDRONEER_PLAY_SEAT")
        if seat then return seat=="A" end
        local f=io.open(os.getenv("HYDRONEER_DIAGNOSTICS_DIR").."/seat.txt","r")
        if not f then return false end
        seat=f:read("*l")
        f:close()
        return seat=="A"
    end
    local pawn=c["Game Character"]
    local function moveNear(a)
        local p=a:K2_GetActorLocation()
        local rotation={Pitch=0,Yaw=0,Roll=0}
        assert(pawn:K2_TeleportTo({X=p.X-150,Y=p.Y,Z=p.Z+110},rotation),"Could not position player near fixture")
        c:SetControlRotation(rotation)
    end
    if op=="forgeprepare" or op=="forgeapproach" or op=="forgeclick" or op=="forgepickup" or op=="forgestatus" then
        local forge
        for _,a in ipairs(FindAllOf("BP_IcehelmMasterwork_C") or {}) do
            if valid(a) then forge=a; break end
        end
        assert(forge,"Icehelm forge is not loaded")
        if op=="forgeapproach" then
            local p=forge.Lever:K2_GetComponentLocation()
            local rotation={Pitch=0,Yaw=0,Roll=0}
            assert(pawn:K2_TeleportTo({X=p.X-160,Y=p.Y,Z=p.Z+50},rotation),"Forge approach failed")
            return forge:GetFName():ToString()
        elseif op=="forgeprepare" then
            assert(isHost(),"Only host can set up the forge fixture")
            local designClass=FindObject("BlueprintGeneratedClass","BP_MasterworkDesign_C")
            if not designClass:IsValid() then designClass=LoadAsset("/Game/WorldObj/Items/Tools/BP_MasterworkDesign.BP_MasterworkDesign_C") end
            local barClass=FindObject("BlueprintGeneratedClass","BP_BarIron_C")
            if not barClass:IsValid() then barClass=LoadAsset("/Game/WorldObj/Items/Resources/BP_BarIron.BP_BarIron_C") end
            local p=forge.DesignBox:K2_GetComponentLocation()
            local position={X=p.X,Y=p.Y,Z=p.Z+25}
            local rotation={Pitch=0,Yaw=0,Roll=0}
            local design=c:GetWorld():SpawnActor(designClass,position,rotation)
            assert(valid(design),"Could not spawn the test design")
            design:PaidForItem()
            design.DesignName=FName("T1Drill")
            design:InitDesign()
            design:ToggleSave(false)
            forge.DesignToMake=design
            local bar=c:GetWorld():SpawnActor(barClass,{X=p.X,Y=p.Y,Z=p.Z+300},rotation)
            assert(valid(bar),"Could not spawn the test bar")
            bar.Weight=300
            bar:SetResourceSize()
            forge:ItemAddedToCrucible(bar)
            return tostring(forge["Ready?"]).." "..tostring(#forge.Contents)
        elseif op=="forgepickup" then
            local p=forge.ItemSpawnLocation:K2_GetComponentLocation()
            local found,best
            for _,drill in ipairs(FindAllOf("BP_DrillT1_C") or {}) do
                if valid(drill) and drill.SpawnType==0 and not drill["PlacedDown?"] then
                    local q=drill:K2_GetActorLocation()
                    local d=(p.X-q.X)^2+(p.Y-q.Y)^2+(p.Z-q.Z)^2
                    if d<500^2 and (not best or d<best) then found,best=drill,d end
                end
            end
            assert(found,"No loose forge drill at the output")
            moveNear(found)
            c:PickUpItem(found)
            assert(valid(c.CarryingItem),"Could not pick up the shared drill")
            return c.CarryingItem:GetFName():ToString()
        elseif op=="forgeclick" then
            forge:OverrideMouseClicked(forge.Lever,c)
            return "clicked"
        end
        return tostring(forge["Ready?"]).." "..tostring(#forge.Contents).." "..forge:GetFName():ToString()
    elseif op=="shoplocate" then
        local rows={}
        for _,class in ipairs({"BP_PipeStraightT1_C","BP_WorldStore_C"}) do
            for _,a in ipairs(FindAllOf(class) or {}) do
                if valid(a) then
                    local p=a:K2_GetActorLocation()
                    rows[#rows+1]=string.format("%s %.0f %.0f %.0f",a:GetFName():ToString(),p.X,p.Y,p.Z)
                end
            end
        end
        return table.concat(rows,"\n")
    elseif op=="cartfixture" or op=="carttake" or op=="carttravel" or op=="cartrelease" or op=="cartclear" or op=="cartframe" then
        local function dot(a,b) return a.X*b.X+a.Y*b.Y+a.Z*b.Z end
        if op=="cartfixture" then
            assert(isHost(),"Only the host can spawn a cart test fixture")
            local cart,ore
            for _,a in ipairs(FindAllOf("BP_ParentItem_C") or {}) do
                if a:IsValid() and a.SpawnType==0 then
                    local class=a:GetClass()
                    local name=class:GetFName():ToString()
                    if name=="BP_FastCart_C" and not cart then cart=a end
                    if name=="BP_OreIron_C" and not ore then ore=class end
                    if cart and ore then break end
                end
            end
            if not cart or not ore then return "fixture unavailable" end
            local rot={Pitch=0,Yaw=0,Roll=0}
            -- Use the open road outside the imported factory for the release sweep.
            cart:K2_SetActorLocationAndRotation({X=22200,Y=5300,Z=465},rot,false,{},true)
            local point=cart.StorageBox:K2_GetComponentLocation()
            local cargo=c:GetWorld():SpawnActor(ore,{X=point.X+15,Y=point.Y+8,Z=point.Z+8},rot)
            assert(valid(cargo),"Could not spawn cargo")
            cargo.Weight=0.2375
            cargo:SetResourceSize()
            cargo:ToggleSave(false)
            cart.AC_Storage:AddItemToStorage(cargo)
            cart.AC_Storage:TryAttachItem(cargo)
            assert(valid(cargo.BeingStoredBy),"Native cart storage rejected the fixture")
            return "stored"
        end
        local cargo
        for _,a in ipairs(FindAllOf("BP_ParentItem_C") or {}) do
            if a:IsValid() and a:GetClass():GetFName():ToString()=="BP_OreIron_C"
                and math.abs(a.Weight-0.2375)<0.0001 then cargo=a; break end
        end
        if not valid(cargo) then return "missing" end
        local attached=cargo:GetAttachParentActor()
        if op=="carttake" then
            local cart=cargo.BeingStoredBy
            assert(valid(cart) and not cart.bHidden,"Fixture cart is unavailable")
            moveNear(cart)
            c:PickUpItem(cart)
            assert(valid(c.CarryingItem) and c.CarryingItem:GetAddress()==cart:GetAddress(),"Cart pickup failed")
            return "held"
        elseif op=="carttravel" then
            assert(valid(c.CarryingItem),"Expected the cart in hand")
            local p=pawn:K2_GetActorLocation()
            local turn={Pitch=0,Yaw=70,Roll=0}
            pawn:K2_SetActorLocationAndRotation({X=p.X+270,Y=p.Y+110,Z=p.Z+420},turn,false,{},true)
            c:SetControlRotation(turn)
            return "moved"
        elseif op=="cartclear" then
            assert(valid(c.CarryingItem),"Expected the cart in hand")
            local p=pawn:K2_GetActorLocation()
            local turn={Pitch=0,Yaw=0,Roll=0}
            pawn:K2_SetActorLocationAndRotation({X=p.X-500,Y=p.Y-300,Z=p.Z+650},turn,false,{},true)
            c:SetControlRotation(turn)
            return "clear"
        elseif op=="cartrelease" then
            assert(valid(c.CarryingItem),"Expected the cart in hand")
            c:DropItem({})
            return valid(c.CarryingItem) and "blocked" or "dropped"
        end
        if not valid(attached) or attached:GetClass():GetFName():ToString()~="BP_FastCart_C" then return "free" end
        local p,a=cargo:K2_GetActorLocation(),attached:K2_GetActorLocation()
        local d={X=p.X-a.X,Y=p.Y-a.Y,Z=p.Z-a.Z}
        local scale=attached:GetActorScale3D()
        local state="native"
        if attached.SpawnType==2 then
            local carrier=attached:GetAttachParentActor()
            if not valid(carrier) then return "detached" end
            local origin=carrier:K2_GetActorLocation()
            local displacement={X=a.X-origin.X,Y=a.Y-origin.Y,Z=a.Z-origin.Z}
            state=dot(displacement,carrier:GetActorForwardVector())<0 and "proxy" or "ahead"
        end
        return string.format("%s %.2f %.2f %.2f %.2f %.2f %.2f",
            state,
            dot(d,attached:GetActorForwardVector())/scale.X,dot(d,attached:GetActorRightVector())/scale.Y,
            dot(d,attached:GetActorUpVector())/scale.Z,a.X,a.Y,a.Z)

    elseif op=="bucketload" or op=="bucketpick" or op=="cartload" or op=="cartpick" or op=="holderstatus" then
        if op=="holderstatus" then
            local rows={}
            for _,a in ipairs(FindAllOf("BP_OreIron_C") or {}) do
                if valid(a) then
                    local p=a:GetAttachParentActor()
                    if valid(p) and p.SpawnType==2 and not p.bHidden then rows[#rows+1]=p:GetClass():GetFName():ToString() end
                end
            end
            return table.concat(rows," ")
        end
        local class=op:sub(1,4)=="cart" and "BP_WoodenCart_C" or "BP_Bucket_C"
        for _,holder in ipairs(FindAllOf(class) or {}) do
            if valid(holder) and holder.SpawnType==0 then
                if op:sub(-4)=="pick" then
                    moveNear(holder)
                    c:PickUpItem(holder)
                    assert(valid(c.CarryingItem),"Container pickup failed")
                    return "held"
                end
                local p=holder:K2_GetActorLocation()
                local ore=FindObject("BlueprintGeneratedClass","BP_OreIron_C")
                assert(ore and ore:IsValid(),"Iron ore class missing")
                local a=c:GetWorld():SpawnActor(ore,{X=p.X,Y=p.Y,Z=p.Z+25},{Pitch=0,Yaw=0,Roll=0})
                assert(valid(a),"Could not spawn the test ore")
                a.Weight=0.25
                a:SetResourceSize()
                holder.AC_Storage:AddItemToStorage(a)
                holder.AC_Storage:TryAttachItem(a)
                assert(valid(a.BeingStoredBy),"Native storage rejected the ore")
                return "stored"
            end
        end
        error("No container")
    elseif op=="truckcargo" or op=="truckmove" or op=="truckstatus" then
        local truck
        for _,a in ipairs(FindAllOf("BP_HydroTruck_C") or {}) do
            if valid(a) and a:GetClass():GetFName():ToString()=="BP_HydroTruck_C" then truck=a; break end
        end
        assert(truck,"No starter truck")
        if op=="truckmove" then
            local p=truck:K2_GetActorLocation()
            truck:K2_SetActorLocation({X=p.X+300,Y=p.Y,Z=p.Z},false,{},true)
            return "moved"
        elseif op=="truckcargo" then
            local p=truck.StorageBox:K2_GetComponentLocation()
            for _,a in ipairs(FindAllOf("BP_Lantern_C") or {}) do
                if valid(a) and a.SpawnType==0 and a["PaidFor?"] then
                    a:K2_SetActorLocation({X=p.X,Y=p.Y,Z=p.Z},false,{},true)
                    truck.AC_Storage:AddItemToStorage(a)
                    truck.AC_Storage:TryAttachItem(a)
                    assert(valid(a.BeingStoredBy) and a.BeingStoredBy:GetAddress()==truck:GetAddress(),"Native truck storage did not attach the lantern")
                    return "stored"
                end
            end
            error("No lantern to store")
        end
        local p=truck:K2_GetActorLocation()
        for _,a in ipairs(FindAllOf("BP_Lantern_C") or {}) do
            if valid(a) then
                local b=a:GetAttachParentActor()
                if valid(b) and truck:GetAddress()==b:GetAddress() then
                    local q=a:K2_GetActorLocation()
                    return string.format("%.1f %.1f %.1f",q.X-p.X,q.Y-p.Y,q.Z-p.Z)
                end
            end
        end
        return "-"
    elseif op=="shopstock" then
        assert(not valid(c.CarryingItem),"Expected an empty hand")
        for _,stock in ipairs(FindAllOf("BP_PipeStraightT1_C") or {}) do
            if valid(stock) and stock.SpawnType==1 then
                for _,store in ipairs(FindAllOf("BP_WorldStore_C") or {}) do
                    if valid(store) and near(stock,store,1300) then
                        moveNear(stock)
                        c["Spawn Store Item"](c,stock)
                        assert(valid(c.CarryingItem) and not c.CarryingItem["PaidFor?"],"Expected an unpaid shop copy")
                        return tostring(stock.StoreSellPrice)
                    end
                end
            end
        end
        error("No iron pipe stock near a world store")
    elseif op=="shopcounter" then
        local pipe=c.CarryingItem
        assert(valid(pipe) and not pipe["PaidFor?"],"Expected the unpaid pipe in hand")
        for _,store in ipairs(FindAllOf("BP_WorldStore_C") or {}) do
            if valid(store) and near(pawn,store,1450) then
                moveNear(store)
                local point=store.BuyBox:K2_GetComponentLocation()
                c:DropItem({})
                assert(not valid(c.CarryingItem),"Drop failed")
                pipe:K2_SetActorLocation({X=point.X,Y=point.Y,Z=point.Z+10},false,{},true)
                return "dropped"
            end
        end
        error("No store near the shopper")
    elseif op=="shopfund" then
        assert(isHost(),"The host supplies the test currency")
        for _,store in ipairs(FindAllOf("BP_WorldStore_C") or {}) do
            if valid(store) and #store.ItemsToBuy>0 then
                for i=1,#store.ItemsToBuy do
                    local item=store.ItemsToBuy[i]
                    if valid(item) and item:GetClass():GetFName():ToString()=="BP_PipeStraightT1_C" and not item["PaidFor?"] then
                        local p=store.CoinSphere:K2_GetComponentLocation()
                        local cls=FindObject("BlueprintGeneratedClass","BP_Coin_C")
                        assert(cls and cls:IsValid(),"Coin class missing")
                        local coin=c:GetWorld():SpawnActor(cls,p,{Pitch=0,Yaw=0,Roll=0})
                        assert(valid(coin),"Coin spawn failed")
                        coin.Amount=100
                        coin:CheckForCostumeChange()
                        coin:PaidForItem()
                        coin:ToggleSave(false)
                        store:HandleBeginOverlap(coin)
                        store:RefreshCurrency()
                        return "funded"
                    end
                end
            end
        end
        error("Expected a pipe in the host checkout basket")
    elseif op=="shopcheckout" then
        for _,store in ipairs(FindAllOf("BP_WorldStore_C") or {}) do
            if valid(store) and near(pawn,store,800) then
                store:OverrideMouseClicked(store.BuyButton,c)
                return "clicked"
            end
        end
        error("No store within checkout reach")
    elseif op=="shopstatus" then
        for _,store in ipairs(FindAllOf("BP_WorldStore_C") or {}) do
            if valid(store) then
                for i=1,#store.ItemsToBuy do
                    local item=store.ItemsToBuy[i]
                    if valid(item) and item:GetClass():GetFName():ToString()=="BP_PipeStraightT1_C"
                        and not item["PaidFor?"] then
                        return tostring(item.StoreSellPrice)
                    end
                end
            end
        end
        return "-"
    elseif op=="lanternpick" then
        for _,a in ipairs(FindAllOf("BP_Lantern_C") or {}) do
            if valid(a) and a.SpawnType==0 and a["PaidFor?"] then
                moveNear(a)
                c:PickUpItem(a)
                assert(valid(c.CarryingItem),"Lantern pickup failed")
                return tostring(a["On?"])
            end
        end
        error("No shared lantern")
    elseif op=="lanterntoggle" then
        local a=c.CarryingItem
        assert(valid(a) and a:GetClass():GetFName():ToString()=="BP_Lantern_C","Expected a lantern in hand")
        local target=not a["On?"]
        a:ToggleLight(target)
        return tostring(target)
    elseif op=="lanternstatus" then
        local rows={}
        for _,a in ipairs(FindAllOf("BP_Lantern_C") or {}) do
            if valid(a) then
                if a.SpawnType==2 and not a.bHidden then rows[#rows+1]="visible prop "..tostring(a["On?"])
                elseif a.SpawnType==0 then rows[#rows+1]="world item "..tostring(a["On?"]) end
            end
        end
        return table.concat(rows,"\n")
    end
    error("Unknown interaction check")
end
