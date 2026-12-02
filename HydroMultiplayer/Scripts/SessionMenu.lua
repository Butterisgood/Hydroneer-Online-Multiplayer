-- Hydroneer opens Escape through BP_GameController.PostOpenUI. The widget
-- pauses in Construct; the controller finishes by selecting GameAndUI.
return function(playing,take,publish,mailbox,host)
    local game=StaticFindObject("/Script/Engine.Default__GameplayStatics")
    local widgets=StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
    local owner,widgetAddress
    local panel,offered,inviteCode,nextInvitePoll
    nextInvitePoll=0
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
    local function invitation(c)
        if not host or (os.getenv("HYDRONEER_MENU_TEST")=="1" and os.getenv("HYDRONEER_SHARE_UI_TEST")~="1") then return end
        local now=os.clock()
        if now>=nextInvitePoll then
            nextInvitePoll=now+0.5
            local file=io.open(mailbox.."/friend-share.txt","r")
            inviteCode=file and file:read("*l")
            if file then file:close() end
        end
        local code=inviteCode
        if not code or not code:match("^[%w%-_]+$") then return end
        local direct = code:sub(1,7)=="HYDRO1-"
        local shareText = direct and "Direct invite hidden. Use Copy Invite." or code
        if offered~=code then
            offered=code
            if not menu(c) then toggle(c) end
        end
        local ui,kind=menu(c)
        if kind~="UI_EscMenu_C" then panel=nil; return end
        local address=ui:GetAddress()
        if not panel or panel.address~=address then
            local camera=ui.ScreenshotCameraButton.Slot
            local cameraPosition,cameraSize=camera:GetPosition(),camera:GetSize()
            local belowCamera=cameraPosition.Y+cameraSize.Y+8
            local function place(widget,y,height)
                local slot=ui.MainCanvas:AddChildToCanvas(widget)
                slot:SetMinimum({X=0,Y=0})
                slot:SetMaximum({X=1,Y=0})
                slot:SetPosition({X=cameraPosition.X,Y=y})
                slot:SetSize({X=cameraSize.X,Y=height})
                slot:SetZOrder(8)
            end
            local input=StaticConstructObject(StaticFindObject("/Script/UMG.EditableTextBox"),ui.WidgetTree)
            input:SetText(FText(shareText))
            input:SetIsReadOnly(true)
            local button=StaticConstructObject(ui.ClearRawResources:GetClass(),ui.WidgetTree)
            local label=StaticConstructObject(ui.ClearRawResources:GetChildAt(0):GetClass(),ui.WidgetTree)
            label:SetText(FText("Copy Invite"))
            label:SetVisibility(3)
            local labelSlot=button:AddChild(label)
            labelSlot:SetHorizontalAlignment(2)
            labelSlot:SetVerticalAlignment(2)
            place(button,belowCamera,54)
            place(input,belowCamera+62,38)
            panel={address=address,input=input,button=button,label=label,code=code}
            if os.getenv("HYDRONEER_SHARE_UI_TEST")=="1" then
                local concealed = input:GetText():ToString() ~= code
                publish("invite-panel-test.txt", concealed and "private" or "ready")
            end
        elseif panel.code~=code then
            panel.input:SetText(FText(shareText))
            panel.code=code
            panel.label:SetText(FText("Copy Invite"))
        end
        if panel.button:IsPressed() then
            panel.pressed=true
        elseif panel.pressed then
            panel.pressed=false
            if panel.button:IsHovered() or panel.button:HasKeyboardFocus() then
                local dll=os.getenv("HYDRONEER_MOD_SCRIPTS").."/MenuSession.dll"
                local copy=package.loadlib(dll,"copy_invite")
                if copy then copy() end
                panel.label:SetText(FText(copy and os.getenv("HYDRONEER_INVITE_COPIED")=="1"
                    and "Copied" or (direct and "Copy Failed. Try Again." or "Select code and press Ctrl+C")))
            end
        end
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
        invitation(c)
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
        if panel and panel.input:IsValid() then panel.input:RemoveFromParent() end
        if panel and panel.button:IsValid() then panel.button:RemoveFromParent() end
        owner,awaitAir,panel,offered,inviteCode=nil,false,nil,nil,nil
        nextInvitePoll=0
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
        invitation(c)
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
