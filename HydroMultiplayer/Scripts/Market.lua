-- Hydroneer's regional stock boards quote BP_GameState.Stocks by StockSaleType.
local kind="StockType_4_0E5920CA472924601A6FC6889ABD4EB1"
local percent="Percent_7_65CDA8284D1DA759A03ED6A3E31FB7D1"
local function valid(o) return o and o:IsValid() end
local function prices(state)
    local result={}
    state.Stocks:ForEach(function(_,ref)
        local row=ref:get()
        result[row[kind]]=row[percent]
    end)
    return result
end
local function encode(values)
    local fields={}
    for i=0,5 do
        if values[i] then fields[#fields+1]=string.format("%d:%.9g",i,values[i]) end
    end
    return table.concat(fields,",")
end
local function apply(state,values)
    local changed=false
    state.Stocks:ForEach(function(_,ref)
        local row=ref:get()
        local n=values[row[kind]]
        if n and math.abs(row[percent]-n)>0.00002 then row[percent]=n; changed=true end
    end)
    if changed then state:UpdateAllStockBoards() end
    return changed
end
local function boards(c)
    local list={}
    for _,b in ipairs(FindAllOf("BP_Stocks_C") or {}) do
        if valid(b) and valid(b:GetWorld()) and b:GetWorld():GetAddress()==c:GetWorld():GetAddress() then list[#list+1]=b end
    end
    return list
end
local function boardId(b)
    local p=b:K2_GetActorLocation()
    return string.format("%d_%d_%d_%d",b.StockSaleType,math.floor(p.X+0.5),math.floor(p.Y+0.5),math.floor(p.Z+0.5))
end
local function start(seat,take,publish,playing)
    local game=StaticFindObject("/Script/Engine.Default__GameplayStatics")
    local state,latest,ack,nextPoll,lastWire,lastSend=nil,nil,0,0,nil,-10
    local queue,serial={},0
    local knownBoards,nextScan={},0
    local subscribers={}
    local boardRevision,worldId
    if seat=="B" then
        RegisterHook("/Game/BP_GameState.BP_GameState_C:DecrementStockPrice",function(ctx,stock,amount,market)
            if not playing() or not valid(state) or ctx:get():GetAddress()~=state:GetAddress() then return end
            local b=market:get()
            local n=amount:get()
            if valid(b) and n>0 and n<=100000 then
                serial=serial+1
                queue[#queue+1]={id=serial,board=boardId(b),amount=n}
            end
        end)
    end
    return function(c)
        local now=game:GetRealTimeSeconds(c)
        if now>=0 and now<nextPoll and nextPoll-now<1 then return end
        nextPoll=now+0.15
        state=game:GetGameState(c)
        if not valid(state) or state:GetClass():GetFName():ToString()~="BP_GameState_C" then return end
        local world=c:GetWorld():GetAddress()
        local revision=_G.HydroActorRevision and _G.HydroActorRevision("BP_Stocks_C")
        if now>=nextScan or world~=worldId or revision~=boardRevision then
            nextScan=now+(revision and 26.3 or 4.3)
            worldId,boardRevision=world,revision
            local present={}
            for _,b in ipairs(boards(c)) do
                local key=boardId(b)
                if not valid(knownBoards[key]) or knownBoards[key]:GetAddress()~=b:GetAddress() then b:UpdateSalePrice() end
                present[key]=b
            end
            knownBoards=present
        end
        local peers=seat=="A" and _G.HydroPeers
        local wire=not peers and take("market.in")
        wire=wire and wire:match("^%d+|(.+)$")
        local output
        if seat=="A" then
            local function sale(wire,previous)
                if not wire then return previous end
                local id,code,count=wire:match("^S1 (%d+) ([%d_%-]+) (%d+)$")
                id,count=tonumber(id),tonumber(count)
                if id==previous+1 and count and count>=1 and count<=100000 then
                    local stock=tonumber(code:match("^(%d+)_%-?%d+_%-?%d+_%-?%d+$"))
                    local current=prices(state)
                    if stock and current[stock] then
                        local b=knownBoards[code]
                        if not valid(b) then
                            for _,other in pairs(knownBoards) do if valid(other) then b=other; break end end
                        end
                        if valid(b) then
                            -- The board argument refreshes its UI. The category
                            -- argument selects the economic row independently.
                            state:DecrementStockPrice(stock,count,b)
                        else
                            -- Both players can be outside the host's streamed
                            -- board areas. Match DecrementStockPrice's per-item
                            -- 5..8 percent reduction, rolled only on the host.
                            local price=current[stock]
                            for i=1,count do
                                price=price*(1-(5+3*math.random())/100)
                                if price<0.000001 then price=0; break end
                            end
                            apply(state,{[stock]=price})
                        end
                        return id
                    end
                end
                return previous
            end
            if peers then
                for id in pairs(subscribers) do if not peers.has(id) then subscribers[id]=nil end end
                for _,id in ipairs(peers.ids()) do
                    local s=subscribers[id] or {ack=0}
                    local msg=peers.take(id,"market.in")
                    s.ack=sale(msg and msg:match("^%d+|(.+)$"),s.ack)
                    subscribers[id]=s
                end
            else ack=sale(wire,ack) end
            local body=encode(prices(state))
            if body=="" then return end
            if peers then
                if lastWire and body~=lastWire then state:UpdateAllStockBoards() end
                for id,s in pairs(subscribers) do
                    local value="M1 "..s.ack.." "..body
                    if s.last~=value or now-lastSend>=1 then
                        peers.publish(id,"market.out",string.format("%d|%s",math.floor(now*1000),value))
                        s.last=value
                    end
                end
                if now-lastSend>=1 then lastSend=now end
                lastWire=body
                return
            end
            output="M1 "..ack.." "..body
            if lastWire and output~=lastWire then state:UpdateAllStockBoards() end
        else
            if wire then
                local id,body=wire:match("^M1 (%d+) ([%d%.,:%+%-eE]+)$")
                if id then
                    local parsed={}
                    for k,v in body:gmatch("(%d+):([^,]+)") do
                        local i,n=tonumber(k),tonumber(v)
                        if i<=5 and n and n>=0 and n<=200 then parsed[i]=n end
                    end
                    if encode(parsed)==body then
                        latest=parsed
                        if queue[1] and queue[1].id<=tonumber(id) then table.remove(queue,1) end
                    end
                end
            end
            if latest then apply(state,latest) end
            local sale=queue[1]
            output=sale and string.format("S1 %d %s %d",sale.id,sale.board,sale.amount) or "S1 0 - 0"
        end
        if output~=lastWire or now-lastSend>=1 then
            -- The relay coalesces identical mailbox contents. Include a
            -- changing envelope so late readers and pending sales get retries.
            publish("market.out",string.format("%d|%s",math.floor(now*1000),output))
            lastSend,lastWire=now,output
        end
    end
end
return {start=start,prices=prices,apply=apply,encode=encode,boards=boards,boardId=boardId}
