-- Hydroneer opens Escape through BP_GameController.PostOpenUI. The widget
-- pauses in Construct; the controller finishes by selecting GameAndUI.
return function(playing,take,publish)
    local game=StaticFindObject("/Script/Engine.Default__GameplayStatics")
    local widgets=StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
    local owner,widgetAddress
    local hooked,locked,awaitAir=false,false,false
    local opens,fastOpens,airHeight=0,0,0

    local function menu(c)
        local ui=c.OpenUI
        if not ui:IsValid() then return end
        local kind=ui:GetClass():GetFName():ToString()
        if kind=="UI_EscMenu_C" or kind=="UI_SettingsMenu_C" then return ui,kind end
    end
    local function unlock(c)
        if locked then
            c:SetIgnoreMoveInput(false)
            c:SetIgnoreLookInput(false)
            locked=false
            publish("menu-state.txt","closed")
        end
        widgetAddress=nil
    end
    local function enter(c,ui,kind,fromHook)
        if widgetAddress~=ui:GetAddress() then
            -- Let Slate consume both pointer and keyboard input. Escape and
            -- settings are separate widgets and PostOpenUI runs for each.
            local focus=kind=="UI_EscMenu_C" and ui.ReturnButton or ui.VideoButton
            widgets:SetInputMode_UIOnlyEx(c,focus,1)
            if not locked then
                c:SetIgnoreMoveInput(true)
                c:SetIgnoreLookInput(true)
                locked=true
            end
            widgetAddress=ui:GetAddress()
            opens=opens+1
            publish("menu-state.txt",tostring(opens))
            if fromHook then fastOpens=fastOpens+1 end
        end
        if game:IsGamePaused(c) then game:SetGamePaused(c,false) end
    end
    local function sync(c,fromHook)
        local ui,kind=menu(c)
        if ui then enter(c,ui,kind,fromHook)
        elseif locked then unlock(c) end
    end
    local function toggle(c)
        c:InpActEvt_EscMenu_K2Node_InputActionEvent_4({KeyName=FName("Escape")})
    end
    local function tick(c)
        if not playing() then return end
        owner=c:GetAddress()
        if not hooked then
            RegisterHook("/Game/BP_GameController.BP_GameController_C:PostOpenUI",function(context)
                if not owner or not playing() then return end
                local controller=context:get()
                if controller:GetAddress()==owner then sync(controller,true) end
            end)
            hooked=true
        end
        sync(c,false)
        -- UIOnly routes Escape away from the controller. The relay sends the
        -- open widget's generation; only this game-thread tick closes it.
        if locked and take("menu-close.request")==tostring(opens) then
            c:CloseAllUI()
            unlock(c)
        end
        if awaitAir then
            local pawn=c["Game Character"]
            if pawn:IsValid() and pawn.CharacterMovement:IsFalling() then
                awaitAir=false
                airHeight=pawn:K2_GetActorLocation().Z
                toggle(c)
            end
        end
    end
    local function release(c,stay)
        owner,awaitAir=nil,false
        local ui,kind=menu(c)
        unlock(c)
        if stay and ui then
            widgets:SetInputMode_GameAndUIEx(c,ui,1,true)
            if kind=="UI_EscMenu_C" then game:SetGamePaused(c,true) end
        end
    end
    local function check(op,ticket,c,publish)
        local pawn=c["Game Character"]
        if op=="air" and not menu(c) and pawn:IsValid() then
            awaitAir=true
            pawn:LaunchCharacter({X=0,Y=0,Z=530},false,true)
        elseif op=="open" and not menu(c) then toggle(c)
        elseif op=="close" and menu(c) then
            toggle(c)
            sync(c,false)
        end
        local ui,kind=menu(c)
        local status=string.format('{"open":%s,"widget":"%s","paused":%s,"inputBlocked":%s,"moveIgnored":%s,"lookIgnored":%s,"worldTime":%.4f,"height":%.2f,"vz":%.2f,"falling":%s,"openHeight":%.2f,"opens":%d,"fastOpens":%d}',
            tostring(ui~=nil),kind or "",tostring(game:IsGamePaused(c)),tostring(locked),tostring(c:IsMoveInputIgnored()),
            tostring(c:IsLookInputIgnored()),game:GetTimeSeconds(c),pawn:K2_GetActorLocation().Z,pawn:GetVelocity().Z,
            tostring(pawn.CharacterMovement:IsFalling()),airHeight,opens,fastOpens)
        publish("pause-"..ticket..".json",status)
    end
    return {tick=tick,release=release,blocked=function() return locked end,check=check}
end
