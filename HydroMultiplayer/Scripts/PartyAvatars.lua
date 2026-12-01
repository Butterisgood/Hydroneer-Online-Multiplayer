-- Host and guests receive a complete roster of the other guest avatars.
-- The existing CoopAvatar handles the main peer. Each additional guest has
-- its own interpolation history, hand mesh and animation blueprint.
local modes={idle=true,walk=true,run=true,back=true,air=true}
local function parsePose(raw)
    if #raw>256 then return end
    local seq,x,y,z,yaw,mode,vx,vy,vz=raw:match(
        "^(%d+) ([-%d.]+) ([-%d.]+) ([-%d.]+) ([-%d.]+) B (%a+) ([-%d.]+) ([-%d.]+) ([-%d.]+)$")
    if not seq or not modes[mode] or #seq>15 then return end
    x,y,z,yaw,vx,vy,vz=tonumber(x),tonumber(y),tonumber(z),tonumber(yaw),tonumber(vx),tonumber(vy),tonumber(vz)
    if not (x and y and z and yaw and vx and vy and vz) or
        math.max(math.abs(x),math.abs(y),math.abs(z),math.abs(yaw),math.abs(vx),math.abs(vy),math.abs(vz))>1e7 then return end
    return {seq=tonumber(seq),loc={X=x,Y=y,Z=z},yaw=yaw,seat="B",state=mode,velocity={X=vx,Y=vy,Z=vz}}
end
local function decodeLook(hex)
    if #hex>8192 or #hex%2~=0 or hex:find("[^%x]") then return end
    return (hex:gsub("..",function(pair) return string.char(tonumber(pair,16)) end))
end
return function(seat,take,scripts,contents,riding,forget)
    local peers={}
    local newAvatar=dofile(scripts.."/CoopAvatar.lua")
    local newSmoother=dofile(scripts.."/SmoothPose.lua")
    local function accept(wire)
        if not wire or wire:sub(1,3)~="P1|" then return end
        local seen={}
        for row in wire:sub(4):gmatch("[^;]+") do
            local id,raw,hex=row:match("^([1-9]%d*)~([^~]+)~(%x*)$")
            if id and #id<=15 and tonumber(id)>=2 and not (seat=="A" and id=="2") then
                local p=peers[id]
                seen[id]=true
                if not p or p.raw~=raw then
                    local pose=parsePose(raw)
                    if pose and (not p or pose.seq>p.pose.seq) then
                        if not p then
                            local smoother=newSmoother()
                            local function push(...)
                                if not riding or not riding(id) then smoother.push(...) end
                            end
                            local update,actor,release=newAvatar(seat,nil,nil,push,contents)
                            p={update=update,actor=actor,release=release,render=smoother.render}
                            peers[id]=p
                        end
                        p.raw,p.pose,p.newPose=raw,pose,true
                    end
                end
                if p and p.hex~=hex then
                    p.hex,p.newLook=hex,decodeLook(hex)
                end
            end
        end
        for id,p in pairs(peers) do
            if not seen[id] then
                if forget then forget(p.actor()) end
                p.release(); peers[id]=nil
            end
        end
    end
    local function tick(c,pawn,lookupHeld)
        accept(take("party.in"))
        for id,p in pairs(peers) do
            local pose=(p.newPose or not p.actor()) and p.pose or nil
            p.update(c,pawn,lookupHeld(id),pose,p.newLook)
            p.newPose,p.newLook=false,nil
        end
    end
    local function render()
        for id,p in pairs(peers) do if not riding or not riding(id) then p.render() end end
    end
    local function actor(id)
        local p=peers[tostring(id)]
        if p then return p.actor() end
    end
    local function location(id)
        local p=peers[tostring(id)]
        if p then return p.pose.loc end
    end
    local function release()
        for id,p in pairs(peers) do
            if forget then forget(p.actor()) end
            p.release(); peers[id]=nil
        end
    end
    return {tick=tick,render=render,actor=actor,location=location,release=release}
end
