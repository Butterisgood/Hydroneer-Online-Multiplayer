local holders=require("../HydroMultiplayer/Scripts/HolderActions")()
local serial=0
local null={IsValid=function() return false end}
local function object()
    serial+=1
    local id=serial
    return {IsValid=function() return true end,GetAddress=function() return id end}
end
local function class(name,super)
    local cls=object()
    cls.GetFName=function() return {ToString=function() return name end} end
    cls.GetSuperStruct=function() return super or null end
    return cls
end
local function array(values)
    return {ForEach=function(_,fn)
        for i,v in ipairs(values) do fn(i,{get=function() return v end}) end
    end}
end
local shelfBase=class("BP_ParentShelf_C")
local rodClass=class("BP_Rod_C")
local world=object()
local function rack(name)
    local r=object()
    local rackClass=class(name,shelfBase)
    r.GetClass=function() return rackClass end
    r.GetWorld=function() return world end
    local slots={object(),object()}
    for i,s in ipairs(slots) do
        s.GetNumChildrenComponents=function() return s.child and 1 or 0 end
        s.K2_GetComponentLocation=function() return {X=i*30,Y=0,Z=0} end
    end
    r.ShelfLocations=array(slots)
    r["Accepted Items"]=array({{Class_3_721954DC4A7EDC6A044AE491E61B2705=rodClass}})
    function r:LoadItemToShelf(a,target) target.child=a; a.parent=target end
    return r,slots
end
local function rod()
    local a=object()
    a.GetClass=function() return rodClass end
    a.GetWorld=function() return world end
    function a:GetActorEnableCollision() return self.collision==true end
    function a:SetActorEnableCollision(on) self.collision=on end
    a.K2_GetActorLocation=function() return {X=50,Y=0,Z=0} end
    a.RootComponent={IsValid=function() return true end,GetAttachParent=function() return a.parent or null end}
    function a:ShelfItem(r) self.BeingStoredBy=r end
    function a:RemoveFromStorage()
        if self.parent then self.parent.child=nil end
        self.parent=nil; self.BeingStoredBy=null
    end
    return a
end
local a,b=rod(),rod()
local r,slots=rack("BP_ShelfRodStorage_C")
local peer=object()
local x=0
peer.K2_GetActorLocation=function() return {X=x,Y=0,Z=0} end
assert(holders.attach(a,r,2) and holders.slot(a,r)==2 and a.collision)
assert(holders.attach(a,r,2) and not holders.attach(b,r,2))
assert(not holders.claimDrop(a,peer,r,1,{0,0,0}))
x=1200
assert(not holders.take(a,peer))
x=0
assert(not holders.claimDrop(a,peer,r,2,{1000,0,0}))
assert(holders.claimDrop(a,peer,r,2,{0,0,0}) and not slots[2].child)
assert(not holders.claimDrop(a,peer,r,2,{0,0,0}))
assert(holders.returnToShelf(a,peer,r,1))
assert(holders.take(a,peer) and not slots[1].child)
x=1200
assert(not holders.returnToShelf(a,peer,r,1))
local toolRack=rack("BP_ShelfToolRack_C")
assert(holders.isShelf(toolRack))
local legacy={}
for i=1,16 do legacy[i]=0 end
local origin,slot,target,to=holders.parseRelease(legacy)
assert(origin==0 and slot==0 and target==0 and to==0)
legacy[16]="shelf"; legacy[17]=12; legacy[18]=2; legacy[19]=13; legacy[20]=1; legacy[21]="-"
origin,slot,target,to=holders.parseRelease(legacy)
assert(holders.releaseFields(origin,slot,target,to)==" shelf 12 2 13 1")
legacy[18]=0
assert(holders.parseRelease(legacy)==nil)
print("Passed occupied shelf, reach, exact-slot binding, quick-drop replay, and drop packet checks.")
