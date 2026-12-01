-- Operator-driven diagnostics for a copied farm. IDs are selected from the
-- lever census so the same physical switches can be used on each run.
return function(c,command)
    if command=="jump" then
        local pawn=c["Game Character"]
        pawn:Jump()
        return "jump requested"
    end
    if command=="land" then
        c["Game Character"]:StopJumping()
        return "jump released"
    end
    local world=c:GetWorld():GetAddress()
    local lines={}
    local placed,on,drilling=0,0,0
    for _,a in ipairs(FindAllOf("BP_ParentDrill_C") or {}) do
        if a:IsValid() and a:GetWorld():IsValid() and a:GetWorld():GetAddress()==world and a["PlacedDown?"] then
            placed=placed+1
            if a["On?"] then on=on+1 end
            if a["Drilling?"] then drilling=drilling+1 end
        end
    end
    lines[1]=string.format("placed=%d switchesOn=%d drilling=%d",placed,on,drilling)
    if command=="collect" then
        StaticFindObject("/Script/Engine.Default__KismetSystemLibrary"):CollectGarbage()
        return "requested normal engine garbage collection"
    end
    if command=="census" then
        for _,class in ipairs({"BP_DirtResource_C","BP_OreIron_C","BP_OreGold_C"}) do
            local live,dying,noRoot,hidden=0,0,0,0
            for _,a in ipairs(FindAllOf(class) or {}) do
                if a:IsValid() and a.SpawnType==0 and a:GetWorld():IsValid() and a:GetWorld():GetAddress()==world then
                    if a:IsActorBeingDestroyed() then dying=dying+1
                    elseif not a.RootComponent:IsValid() then noRoot=noRoot+1
                    else live=live+1; if a.bHidden then hidden=hidden+1 end end
                end
            end
            lines[#lines+1]=string.format("%s live=%d hidden=%d destroyed=%d noRoot=%d",class,live,hidden,dying,noRoot)
        end
        return table.concat(lines,"\n")
    end
    for _,a in ipairs(FindAllOf("BP_LogicLever_C") or {}) do
        if a:IsValid() and a:GetWorld():IsValid() and a:GetWorld():GetAddress()==world and a["PlacedDown?"] then
            local p=a:K2_GetActorLocation()
            local key=string.format("%.0f,%.0f,%.0f",p.X,p.Y,p.Z)
            if command==key and os.getenv("HYDRONEER_PLAY_SEAT")=="A" then
                a:LMBDownIsTarget(a.Lever,c.CarryingItem,c)
                lines[#lines+1]="clicked "..key
            else lines[#lines+1]=key end
        end
    end
    return table.concat(lines,"\n")
end
