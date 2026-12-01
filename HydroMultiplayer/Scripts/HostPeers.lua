-- The host transport owns the roster. Every authenticated guest has a separate
-- mailbox, so simultaneous commands and their acknowledgements stay paired.
return function(folder,take,publish)
    local ids,present={},{}
    local function refresh()
        local f=io.open(folder.."/peers.txt","r")
        if not f then return end
        local row=f:read("*l") or ""
        f:close()
        local nextIds,nextPresent={},{}
        for id in row:gmatch("%d+") do
            nextIds[#nextIds+1]=id
            nextPresent[id]=true
        end
        ids,present=nextIds,nextPresent
    end
    return {refresh=refresh,ids=function() return ids end,has=function(id) return present[id] end,
        take=function(id,name) if present[id] then return take("peers/"..id.."/"..name) end end,
        publish=function(id,name,value) if present[id] then publish("peers/"..id.."/"..name,value) end end}
end
