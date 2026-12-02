-- The host sends cargo in the storage actor's local coordinates. On an observer,
-- attach it to the visible prop or chassis so both move in the same render frame.
return function(seat,tracked,truck)
    local function valid(a) return a and a:IsValid() end
    local function same(a,b) return valid(a) and valid(b) and a:GetAddress()==b:GetAddress() end
    local none=FName("None")
    local active={}
    local function isCart(class) return class:match("^BP_%w+Cart_C$")~=nil end
    local function supports(class)
        return isCart(class) or class=="BP_Bucket_C" or class=="BP_Pan_C" or class=="BP_ItemPallet_C" or class=="BP_HydroTruck_C"
    end
    local function dot(a,b) return a.X*b.X+a.Y*b.Y+a.Z*b.Z end
    local function vector(v) return {X=v.X,Y=v.Y,Z=v.Z} end
    local function read(actor,parent,id,parentRecord,p,frames)
        if not valid(parent) then return end
        local class=parentRecord and parentRecord.class or parent:GetClass():GetFName():ToString()
        if not supports(class) or (id==0 and class~="BP_HydroTruck_C") then return end
        local prop=parentRecord and parentRecord.displayActor
        if valid(prop) and same(actor.RootComponent:GetAttachParent(),prop.RootComponent) then parent=prop end
        local address=parent:GetAddress()
        local frame=frames[address]
        if not frame then
            frame={origin=vector(parent:K2_GetActorLocation()),scale=vector(parent:GetActorScale3D()),
                x=vector(parent:GetActorForwardVector()),y=vector(parent:GetActorRightVector()),
                z=vector(parent:GetActorUpVector())}
            frames[address]=frame
        end
        local o,x,y,z,scale=frame.origin,frame.x,frame.y,frame.z,frame.scale
        local d={X=p[1]-o.X,Y=p[2]-o.Y,Z=p[3]-o.Z}
        if math.min(math.abs(scale.X),math.abs(scale.Y),math.abs(scale.Z))<0.001 then return end
        local f,r,u=actor:GetActorForwardVector(),actor:GetActorRightVector(),actor:GetActorUpVector()
        return string.format("%d,%.2f,%.2f,%.2f,%.2f,%.2f,%.2f",
            id,dot(d,x)/scale.X,dot(d,y)/scale.Y,dot(d,z)/scale.Z,math.deg(math.asin(math.max(-1,math.min(1,dot(f,z))))),
            math.deg(math.atan(dot(f,y),dot(f,x))),math.deg(math.atan(-dot(r,z),dot(u,z))))
    end
    local function setOffset(root,fields)
        root:K2_SetRelativeLocationAndRotation({X=fields[2],Y=fields[3],Z=fields[4]},
            {Pitch=fields[5],Yaw=fields[6],Roll=fields[7]},false,{},true)
    end
    local function detach(rec)
        local a=rec.actor
        local root=valid(a) and a.RootComponent
        if valid(root) and rec.attachedTo and same(root:GetAttachParent(),rec.attachedTo) then
            a:K2_DetachFromActor(1,1,1)
            if valid(rec.previousParent) then
                a:K2_AttachToComponent(rec.previousParent,rec.previousSocket,1,1,1,false)
                root:K2_SetRelativeLocationAndRotation(rec.previousPosition,rec.previousRotation,false,{},true)
                root:SetRelativeScale3D(rec.previousScale)
            elseif seat=="A" and rec.anchor then
                local parent=tracked[rec.anchor[1]]
                local cart=parent and parent.isCart and parent.actor
                -- A guest can drop before the remote prop has been retired.
                -- The host storage still owns the item even if its native root was detached.
                if valid(cart) and same(a.BeingStoredBy,cart) and valid(cart.RootComponent) then
                    root:SetSimulatePhysics(false)
                    if a:K2_AttachToComponent(cart.RootComponent,none,1,1,1,false) then
                        setOffset(root,rec.anchor)
                    end
                end
            end
        end
        rec.attachedTo,rec.previousParent,rec.previousSocket=nil,nil,nil
        rec.previousPosition,rec.previousRotation,rec.previousScale,rec.attachedToken=nil,nil,nil,nil
    end
    local function update(rec,token,held)
        if token~=rec.anchorToken then
            local old=rec.anchor
            rec.anchorToken,rec.anchor=token,nil
            if type(token)=="string" then
                local fields={}
                for field in token:gmatch("[^,]+") do fields[#fields+1]=tonumber(field) end
                if #fields==7 and fields[1]>=0 and math.max(math.abs(fields[2]),math.abs(fields[3]),math.abs(fields[4]))<2000 then
                    rec.anchor=fields
                end
            end
            if old and (not rec.anchor or old[1]~=rec.anchor[1]) then detach(rec) end
        end
        if rec.anchor and not held then active[rec]=true
        else active[rec]=nil; detach(rec) end
    end
    local function render()
        for rec in pairs(active) do
            local a,fields=rec.actor,rec.anchor
            local parent=tracked[fields[1]]
            local prop=parent and parent.displayActor
            local base=fields[1]==0 and truck and truck() or parent and parent.actor
            local follow=valid(prop) and (not parent.isCart or parent.owner~="-") and prop or seat=="B" and base
            if not valid(a) then
                active[rec]=nil
            elseif valid(follow) and not same(a,follow) then
                local root,component=a.RootComponent,follow.RootComponent
                if valid(root) and valid(component) then
                    -- Keep the native attachment while the local player carries or drops the cart.
                    local localCart=seat=="B" and parent and parent.isCart
                        and (parent.owner=="B" or parent.releaseSeq)
                        and same(a.BeingStoredBy,base) and same(a:GetAttachParentActor(),base)
                    if not localCart and not same(root:GetAttachParent(),component) then
                        detach(rec)
                        if seat=="A" then
                            rec.previousParent,rec.previousSocket=root:GetAttachParent(),root:GetAttachSocketName()
                            if valid(rec.previousParent) then
                                local p,r,s=root.RelativeLocation,root.RelativeRotation,root.RelativeScale3D
                                rec.previousPosition={X=p.X,Y=p.Y,Z=p.Z}
                                rec.previousRotation={Pitch=r.Pitch,Yaw=r.Yaw,Roll=r.Roll}
                                rec.previousScale={X=s.X,Y=s.Y,Z=s.Z}
                            end
                        end
                        if a:K2_AttachToComponent(component,none,1,1,1,false) then
                            rec.attachedTo,rec.attachedToken=component,nil
                        end
                    end
                    if localCart then
                        rec.attachedToken=nil
                    elseif same(root:GetAttachParent(),component) and rec.attachedToken~=rec.anchorToken then
                        setOffset(root,fields)
                        rec.attachedToken=rec.anchorToken
                    end
                end
            else detach(rec) end
        end
    end
    local function detachChildren(parentId)
        for rec in pairs(active) do
            if rec.anchor[1]==parentId then detach(rec) end
        end
    end
    local function restoreCart(parentId)
        local parent=tracked[parentId]
        local cart=parent and parent.actor
        if not valid(cart) or not valid(cart.RootComponent) then return end
        for rec in pairs(active) do
            local cargo=rec.actor
            if rec.anchor[1]==parentId and valid(cargo) and same(cargo.BeingStoredBy,cart)
                and valid(cargo.RootComponent) then
                detach(rec)
                local root,component=cargo.RootComponent,cart.RootComponent
                if not same(root:GetAttachParent(),component) then
                    root:SetSimulatePhysics(false)
                    cargo:K2_AttachToComponent(component,none,1,1,1,false)
                end
                if same(root:GetAttachParent(),component) then setOffset(root,rec.anchor) end
            end
        end
    end
    local function release()
        for rec in pairs(active) do detach(rec) end
        active={}
    end
    return {supports=supports,isCart=isCart,read=read,update=update,render=render,detachChildren=detachChildren,restoreCart=restoreCart,release=release,
        forget=function(rec) active[rec]=nil end}
end
