-- Run the iron drill's normal visual stroke on the host. Read Ram on the
-- guest independently; a callback or packet count alone cannot prove it moved.
return function(command,c,pos,host,state,each,spawn)
    assert(os.getenv("HYDRONEER_MENU_TEST")=="1","Use the disposable menu playtest")
    local site={X=pos.X+800,Y=pos.Y,Z=pos.Z-380}
    local rig
    each("BP_DrillT1_C",c,function(actor)
        local p=actor:K2_GetActorLocation()
        if actor["PlacedDown?"] and (p.X-site.X)^2+(p.Y-site.Y)^2+(p.Z-site.Z)^2<16^2 then
            assert(not rig,"Multiple iron drills at the animation test site")
            rig=actor
        end
    end)
    if command=="ramsetup" then
        assert(host and not rig,"Expected an empty drill test site on the host")
        rig=spawn(c,"BP_DrillT1_C",site)
        state.qaRamName=rig:GetFName():ToString()
        rig.RootComponent:SetSimulatePhysics(false)
        rig:ItemIsBuilt(StaticFindObject("/Script/Engine.Default__Actor").Owner)
        rig:ToggleSave(false)
    elseif command=="ramnear" then
        local pawn=c["Game Character"]
        pawn:K2_SetActorLocation({X=site.X-230,Y=site.Y,Z=site.Z+85},false,{},true)
        c:SetControlRotation({Pitch=-12,Yaw=0,Roll=0})
    elseif command=="ramstroke" then
        assert(host and rig and rig:GetFName():ToString()==state.qaRamName,"Expected the host test drill")
        rig:OverridePlayOneShotAnim()
    elseif command=="ramclear" then
        if host and rig and rig:GetFName():ToString()==state.qaRamName then rig:K2_DestroyActor() end
        state.qaRamName=nil
        return {cleared=true}
    end
    if not rig then return {found=false} end
    local p=rig.Ram.RelativeLocation
    return {found=true,x=p.X,y=p.Y,z=p.Z,drilling=rig["Drilling?"]}
end
