-- ShelfLocations and the saved shelf inventory use the same ordered slots
-- on rod holders, tool racks, weapon racks, and the other BP_ParentShelf builds.
return function()
    local known={}
    local acceptedClass="Class_3_721954DC4A7EDC6A044AE491E61B2705"
    local function valid(o) return o and o:IsValid() end
    local function same(a,b) return valid(a) and valid(b) and a:GetAddress()==b:GetAddress() end
    local function isShelf(a)
        if not valid(a) then return false end
        local cls=a:GetClass()
        local name=cls:GetFName():ToString()
        if known[name]~=nil then return known[name] end
        while valid(cls) do
            if cls:GetFName():ToString()=="BP_ParentShelf_C" then known[name]=true; return true end
            cls=cls:GetSuperStruct()
        end
        known[name]=false
        return false
    end
    local function slot(actor,shelf)
        if not valid(actor) or not isShelf(shelf) or not valid(actor.RootComponent) then return 0 end
        local parent=actor.RootComponent:GetAttachParent()
        if not valid(parent) then return 0 end
        local index,result=0,0
        shelf.ShelfLocations:ForEach(function(_,ref)
            index=index+1
            if same(ref:get(),parent) then result=index end
        end)
        return result
    end
    local function location(shelf,n)
        if not isShelf(shelf) or type(n)~="number" or n<1 or n%1~=0 then return end
        local index,result=0,nil
        shelf.ShelfLocations:ForEach(function(_,ref)
            index=index+1
            if index==n then result=ref:get() end
        end)
        return result
    end
    local function accepts(shelf,actor)
        local cls=actor:GetClass()
        local accepted=false
        shelf["Accepted Items"]:ForEach(function(_,ref)
            if same(ref:get()[acceptedClass],cls) then accepted=true end
        end)
        return accepted
    end
    local function near(peer,x,y,z)
        if not valid(peer) then return false end
        local p=peer:K2_GetActorLocation()
        return (p.X-x)^2+(p.Y-y)^2+(p.Z-z)^2<=650^2
    end
    local function detach(actor)
        if not valid(actor) then return false end
        local shelf=actor.BeingStoredBy
        if not valid(shelf) then return true end
        if not isShelf(shelf) then return false end
        actor:RemoveFromStorage()
        return not valid(actor.BeingStoredBy)
    end
    local function take(actor,peer)
        if not valid(actor) then return false end
        if not valid(actor.BeingStoredBy) then return true end
        local p=actor:K2_GetActorLocation()
        return near(peer,p.X,p.Y,p.Z) and detach(actor)
    end
    local function attach(actor,shelf,n)
        if not valid(actor) or not isShelf(shelf) or not same(actor:GetWorld(),shelf:GetWorld()) then return false end
        local target=location(shelf,n)
        if not valid(target) then return false end
        if same(actor.BeingStoredBy,shelf) and slot(actor,shelf)==n then
            if not actor:GetActorEnableCollision() then actor:SetActorEnableCollision(true) end
            return true
        end
        if target:GetNumChildrenComponents()~=0 or not accepts(shelf,actor) then return false end
        if not detach(actor) then return false end
        actor:ShelfItem(shelf)
        shelf:LoadItemToShelf(actor,target)
        if slot(actor,shelf)==n then
            -- A remote carry disables collision at actor level. The shelf
            -- Blueprint configures its mesh profile when mounting the item.
            actor:SetActorEnableCollision(true)
            return true
        end
        detach(actor)
        return false
    end
    local function returnToShelf(actor,peer,shelf,n)
        local target=location(shelf,n)
        if not valid(target) then return false end
        local p=target:K2_GetComponentLocation()
        return near(peer,p.X,p.Y,p.Z) and attach(actor,shelf,n)
    end
    local function claimDrop(actor,peer,shelf,n,p)
        if not valid(actor) or not same(actor.BeingStoredBy,shelf) or n<=0 or slot(actor,shelf)~=n then return false end
        return near(peer,p[1],p[2],p[3]) and take(actor,peer)
    end
    local function releaseFields(origin,from,target,to)
        if (origin or 0)==0 and (target or 0)==0 then return "" end
        return string.format(" shelf %d %d %d %d",origin or 0,from or 0,target or 0,to or 0)
    end
    local function parseRelease(f)
        if #f==16 then return 0,0,0,0 end
        if #f~=21 or f[16]~="shelf" then return nil end
        for i=17,20 do
            if type(f[i])~="number" or f[i]<0 or f[i]%1~=0 or f[i]>2147483647 then return nil end
        end
        if (f[17]==0)~=(f[18]==0) or (f[19]==0)~=(f[20]==0) then return nil end
        return f[17],f[18],f[19],f[20]
    end
    return {isShelf=isShelf,slot=slot,take=take,detach=detach,attach=attach,returnToShelf=returnToShelf,
        claimDrop=claimDrop,releaseFields=releaseFields,parseRelease=parseRelease}
end
