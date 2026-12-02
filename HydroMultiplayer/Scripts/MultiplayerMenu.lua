-- Add a page to the existing title screen. Hydroneer's customization tab already
-- binds its inner Slate button to a Blueprint event for mouse and keyboard use.
local tabPath = "/Game/Joe_Characters/BP/Customization/Widgets/UI_CustomizationTab.UI_CustomizationTab_C"
local mainPath = "/Game/UI/MainMenu/UI_MainMenu.UI_MainMenu_C"
local savePath = "/Game/UI/MainMenu/UI_Menu_SaveManager.UI_Menu_SaveManager_C"
local continueButton = "BndEvt__UI_MainMenu_ContinueButton_1_K2Node_ComponentBoundEvent_14_OnButtonClickedEvent__DelegateSignature"
local selectSave = "BndEvt__UI_SaveEntry_Button_0_K2Node_ComponentBoundEvent_0_OnButtonClickedEvent__DelegateSignature"
local playSave = "BndEvt__UI_Menu_SaveManager_H_ButtonMetal2_C_1_K2Node_ComponentBoundEvent_8_OnButtonPressedEvent__DelegateSignature"
local pressed = "BndEvt__UI_CustomizationOption_Button_Option_K2Node_ComponentBoundEvent_1_OnButtonPressedEvent__DelegateSignature"
local stockRows = {"NewGameButton", "SaveManagerButton", "TutorialButton", "SettingsPanelButton",
    "ModsButton", "PatchNotesButton", "CreditsButton"}
local visible, collapsed, passThrough = 0, 1, 3
local transports = {steam=true, radmin=true, lan=true}

local function valid(object)
    return object and object:IsValid()
end

local function stringValue(value)
    return type(value) == "string" and value or value:ToString()
end

return function(onAction)
    local library = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
    local state, hooked, setupError
    local seekTitle, nextLookup = true, 0
    local message, busy, progress = "", false, nil
    local hostPicker, testSlot, hostTransport
    local dormant

    local function place(s, widget, x, y, width, height)
        local slot = s.canvas:AddChildToCanvas(widget)
        assert(valid(slot), "Could not add the multiplayer control to the menu")
        s.added[#s.added + 1] = widget
        s.owned[widget:GetAddress()] = true
        slot:SetMinimum({X=0, Y=0.5})
        slot:SetMaximum({X=0, Y=0.5})
        slot:SetPosition({X=x, Y=y})
        slot:SetSize({X=width, Y=height})
        slot:SetZOrder(4)
    end

    local function button(s, class, key, title, y)
        local tab = library:Create(s.controller, class, s.controller)
        assert(valid(tab) and valid(tab.Button_Option) and valid(tab.Text_Option), "Could not create the multiplayer button")
        local inner = tab.Button_Option
        -- Keep the game's input button and delegate intact. Paint its stock
        -- title-screen texture through UImage's setter, leaving FSlateBrush
        -- ownership and resource lifetimes entirely to UMG.
        local overlay = inner:GetParent()
        local image = StaticConstructObject(StaticFindObject("/Script/UMG.Image"), tab.WidgetTree)
        assert(valid(image), "Could not create the wooden button image")
        image:SetBrushFromTexture(s.menu.NewGameButton.WidgetStyle.Normal.ResourceObject, false)
        image:SetVisibility(passThrough)
        local imageSlot = overlay:AddChildToOverlay(image)
        imageSlot:SetHorizontalAlignment(0)
        imageSlot:SetVerticalAlignment(0)
        inner:SetRenderOpacity(0)
        local original = s.menu.NewGameButton:GetChildAt(0)
        local caption = StaticConstructObject(original:GetClass(), tab.WidgetTree)
        assert(valid(caption), "Could not create the title button caption")
        caption:SetText(FText(title))
        caption:SetRenderTransformPivot({X=0,Y=0.5})
        local scale = original.Font.Size / caption.Font.Size
        caption:SetRenderScale({X=scale,Y=scale})
        caption:SetVisibility(passThrough)
        local captionSlot = overlay:AddChildToOverlay(caption)
        captionSlot:SetHorizontalAlignment(1)
        captionSlot:SetVerticalAlignment(2)
        captionSlot:SetPadding({Left=8, Top=0, Right=0, Bottom=0})
        place(s, tab, 70, y, 300, 56)
        s.buttons[key], s.actions[tab:GetAddress()] = tab, key
        s.images[key] = image
    end

    local function label(s, text, y, height, size)
        local original = s.menu.NewGameButton:GetChildAt(0)
        local widget = StaticConstructObject(original:GetClass(), s.menu.WidgetTree)
        assert(valid(widget), "Could not create the multiplayer menu text")
        local scale = size / widget.Font.Size
        widget:SetRenderTransformPivot({X=0,Y=0})
        widget:SetRenderScale({X=scale,Y=scale})
        widget:SetText(FText(text))
        widget:SetJustification(0)
        widget:SetAutoWrapText(true)
        place(s, widget, 76, y, 290 / scale, height / scale)
        return widget
    end

    local function inviteField(s)
        local tree = s.menu.WidgetTree
        local original = s.menu.NewGameButton:GetChildAt(0)
        local overlay = StaticConstructObject(StaticFindObject("/Script/UMG.Overlay"), tree)
        local wood = StaticConstructObject(StaticFindObject("/Script/UMG.Image"), tree)
        local input = StaticConstructObject(StaticFindObject("/Script/UMG.EditableText"), tree)
        assert(valid(overlay) and valid(wood) and valid(input), "Could not create the invite field")

        wood:SetBrushFromTexture(s.menu.NewGameButton.WidgetStyle.Normal.ResourceObject, false)
        wood:SetVisibility(passThrough)
        local background = overlay:AddChildToOverlay(wood)
        background:SetHorizontalAlignment(0)
        background:SetVerticalAlignment(0)

        local font = input.WidgetStyle.Font
        font.FontObject = original.Font.FontObject
        font.TypefaceFontName = original.Font.TypefaceFontName
        font.Size = original.Font.Size
        local color = original.ColorAndOpacity.SpecifiedColor
        local foreground = input.WidgetStyle.ColorAndOpacity
        foreground.SpecifiedColor = {R=color.R, G=color.G, B=color.B, A=color.A}
        foreground.ColorUseRule = 0

        -- Slate dims its built-in hint. Draw the hint separately so the
        -- invite itself keeps the title buttons' text color.
        local hint = StaticConstructObject(original:GetClass(), tree)
        assert(valid(hint), "Could not create the invite hint")
        hint:SetText(FText("Paste invite code"))
        hint:SetJustification(0)
        local hintFont = hint.Font
        hintFont.FontObject = font.FontObject
        hintFont.TypefaceFontName = font.TypefaceFontName
        hintFont.Size = font.Size
        local hintColor = hint.ColorAndOpacity
        hintColor.SpecifiedColor = {R=0.94, G=0.66, B=0.28, A=1}
        hintColor.ColorUseRule = 0
        hint:SetVisibility(passThrough)
        local hintSlot = overlay:AddChildToOverlay(hint)
        hintSlot:SetHorizontalAlignment(0)
        hintSlot:SetVerticalAlignment(2)
        local padding = {Left=14, Top=0, Right=14, Bottom=0}
        hintSlot:SetPadding(padding)
        local field = overlay:AddChildToOverlay(input)
        field:SetHorizontalAlignment(0)
        field:SetVerticalAlignment(2)
        field:SetPadding(padding)
        place(s, overlay, 70, -128, 410, 56)
        s.invite, s.inviteRow, s.inviteHint = input, overlay, hint
        s.inviteWasEmpty = true
    end

    local function updateInviteHint(s)
        local empty = stringValue(s.invite:GetText()) == ""
        if empty ~= s.inviteWasEmpty then
            s.inviteHint:SetVisibility(empty and passThrough or collapsed)
            s.inviteWasEmpty = empty
        end
    end

    local function show(s, submenu, focus)
        if submenu and not s.submenu then
            for _, row in ipairs(s.originals) do
                row.visibility = row.widget:GetVisibility()
                row.widget:SetVisibility(collapsed)
            end
        elseif s.submenu and not submenu then
            for _, row in ipairs(s.originals) do row.widget:SetVisibility(row.visibility) end
        end
        s.submenu = submenu
        for key, tab in pairs(s.buttons) do
            local onPage = key=="multiplayer" and not submenu
                or submenu and (key=="back" or (s.joining and key=="submit")
                    or (s.networkPicker and transports[key])
                    or (not s.joining and not s.networkPicker and (key=="host" or key=="join")))
            tab:SetVisibility(onPage and visible or collapsed)
            -- The native tab selects itself by disabling the outer UserWidget.
            tab:SetIsEnabled(not busy or key == "multiplayer")
            tab.Button_Option:SetIsEnabled(not busy or key == "multiplayer")
        end
        s.inviteRow:SetVisibility(submenu and s.joining and visible or collapsed)
        s.invite:SetIsEnabled(not busy)
        if s.joining then updateInviteHint(s) end
        s.heading:SetVisibility(submenu and passThrough or collapsed)
        s.heading:SetText(FText(s.networkPicker and "Host" or s.joining and "Join Game" or "Multiplayer"))
        s.status:SetVisibility(submenu and passThrough or collapsed)
        s.status:SetText(FText(message))
        s.progress:SetVisibility(submenu and progress ~= nil and passThrough or collapsed)
        if progress ~= nil then s.progress:SetPercent(progress / 100) end
        if focus then
            local key = s.networkPicker and "steam" or submenu and "host" or "multiplayer"
            local widget = s.joining and s.invite or s.buttons[key].Button_Option
            widget:SetUserFocus(s.controller)
        end
    end

    local function action(key)
        local s = state
        if not s or busy then return end
        if not key then return end
        s.dirty = true
        if key == "multiplayer" and not s.submenu then
            show(s, true, true)
        elseif s.submenu and key == "back" then
            if hostPicker then s.menu:CloseUI(); hostPicker = nil end
            local wasSubpage = s.joining or s.networkPicker
            s.joining, s.networkPicker, message = false, false, ""
            s.invite:SetText(FText(""))
            show(s, wasSubpage, true)
        elseif s.submenu and key == "host" and not s.joining and not s.networkPicker then
            s.networkPicker, message = true, ""
            show(s, true, true)
        elseif s.submenu and s.networkPicker and transports[key] then
            hostTransport, s.networkPicker = key, false
            show(s, true, false)
            s.menu[continueButton](s.menu)
            local picker = s.menu.OpenWidget
            if valid(picker) and picker:GetClass():GetFName():ToString() == "UI_Menu_SaveManager_C" then
                hostPicker = picker:GetAddress()
            end
        elseif s.submenu and key == "join" and not s.joining and not s.networkPicker then
            if hostPicker then s.menu:CloseUI(); hostPicker = nil end
            s.joining,message=true,""
            show(s, true, true)
        elseif s.submenu and s.joining and key == "submit" then
            local invite=stringValue(s.invite:GetText()):match("^%s*(.-)%s*$")
            if #invite<84 or #invite>129 or not invite:match("^[%w_%-]+$") then
                message="Paste the full invite from your host."
                return
            end
            onAction("join", s.controller, s.menu, nil, nil, nil, invite)
        end
    end

    local function accepted(context)
        if not hostPicker then return end
        local picker = context:get()
        if picker:GetAddress() ~= hostPicker then return end
        local slot = stringValue(picker.CurrentSelectedSave)
        if slot == "" then return end
        local transport = hostTransport
        hostPicker, testSlot, hostTransport = nil, nil, nil
        onAction("host", picker:GetOwningPlayer(), nil, slot, picker.CheckboxCreative:IsChecked(),
            picker.CheckboxResourceClearer:IsChecked(), nil, transport)
    end

    local function remove(s)
        if s.submenu then
            for _, row in ipairs(s.originals) do row.widget:SetVisibility(row.visibility) end
        end
        for _, row in ipairs(s.originals) do
            if row.position then
                row.widget.Slot:SetPosition(row.position)
                row.widget.Slot:SetSize(row.size)
            end
        end
        for _, widget in ipairs(s.added) do widget:RemoveFromParent() end
    end

    local function installHooks()
        if hooked then return end
        RegisterHook(tabPath .. ":" .. pressed, function(context)
            local tab=context:get()
            local key=state and state.actions[tab:GetAddress()]
            if key then action(key) end
        end)
        -- The real Play graph calls one of these only after save selection and
        -- resolution of any cloud conflict. It remains solely responsible for
        -- loading the world. Hooks on the generic Play button would fire too early.
        RegisterHook(savePath .. ":ContinueMainGame", accepted)
        RegisterHook(savePath .. ":ContinueDLC01", accepted)
        RegisterHook(mainPath .. ":Construct", function()
            seekTitle, nextLookup, setupError = true, 0, nil
        end)
        RegisterHook(mainPath .. ":Destruct", function(context)
            if state and state.address == context:get():GetAddress() then
                -- Keep only Lua scalars for the case where Slate reconstructs
                -- this same menu. No UObject wrappers survive world unload.
                local rows = {}
                for index, row in ipairs(state.originals) do
                    rows[index] = {position=row.position, size=row.size, visibility=row.visibility}
                end
                dormant = {address=state.address, owned=state.owned, actions=state.actions,
                    rows=rows, submenu=state.submenu}
                state, busy, message, progress, seekTitle = nil, false, "", nil, false
            end
        end)
        hooked = true
    end

    local function build(s)
        local class = StaticFindObject(tabPath)
        if not valid(class) then class = LoadAsset(tabPath) end
        assert(valid(class), "Could not load the title menu button class")
        installHooks()
        for _, name in ipairs(stockRows) do
            local widget = s.menu[name]
            local p, z = widget.Slot:GetPosition(), widget.Slot:GetSize()
            s.originals[#s.originals + 1] = {widget=widget, position={X=p.X,Y=p.Y}, size={X=z.X,Y=z.Y}}
        end
        s.originals[#s.originals + 1] = {widget=s.menu.QuitPanelButton}
        button(s, class, "multiplayer", "Multiplayer", -83)
        button(s, class, "host", "Host Game", -120)
        button(s, class, "join", "Join Game", -50)
        button(s, class, "steam", "Steam", -120)
        button(s, class, "radmin", "Radmin VPN", -56)
        button(s, class, "lan", "LAN", 8)
        button(s, class, "submit", "Connect", -56)
        button(s, class, "back", "Back", 72)
        inviteField(s)
        s.heading = label(s, "Multiplayer", -200, 62, 38)
        s.status = label(s, message, 152, 160, 21)
        s.progress = StaticConstructObject(StaticFindObject("/Script/UMG.ProgressBar"), s.menu.WidgetTree)
        assert(valid(s.progress), "Could not create the world download indicator")
        s.progress:SetFillColorAndOpacity({R=0.72,G=0.43,B=0.12,A=1})
        place(s, s.progress, 76, 137, 281, 11)
        for index = 1, #stockRows do
            local row = s.originals[index]
            local offset = index <= 2 and index - 1 or index
            row.widget.Slot:SetPosition({X=row.position.X, Y=-209 + 63 * offset})
            row.widget.Slot:SetSize({X=row.size.X, Y=56})
        end
        show(s, false, false)
    end

    local function tick(controller)
        if state then
            if state.dirty then show(state, state.submenu, false); state.dirty = false end
            if state.joining then updateInviteHint(state) end
            if hostPicker then
                local picker = state.menu.OpenWidget
                if not valid(picker) or picker:GetAddress() ~= hostPicker or not picker:IsInViewport() then
                    hostPicker, testSlot, hostTransport = nil, nil, nil
                elseif testSlot then
                    if testSlot == stringValue(picker.CurrentSelectedSave) and picker.ButtonLoadSave:GetIsEnabled() then
                        testSlot = nil
                        picker[playSave](picker)
                        return
                    elseif testSlot ~= stringValue(picker.CurrentSelectedSave) then
                        local entries = picker.ScrollBox_0
                        for index = 0, entries:GetChildrenCount() - 1 do
                            local entry = entries:GetChildAt(index)
                            if stringValue(entry.SaveName) == testSlot then entry[selectSave](entry); break end
                        end
                    end
                end
            end
            local current
            for key, tab in pairs(state.buttons) do
                if not hostPicker and tab:GetVisibility() == visible and tab.Button_Option:GetIsEnabled()
                    and tab.Button_Option:IsHovered() then
                    current=key
                    break
                end
            end
            for key, tab in pairs(state.buttons) do
                local tint = key==current and (tab.Button_Option:IsPressed() and 0.58 or 0.79) or 1
                if state.tints[key] ~= tint then
                    state.images[key]:SetColorAndOpacity({R=tint,G=tint,B=tint,A=1})
                    state.tints[key]=tint
                end
            end
            return
        end
        if not seekTitle or os.clock() < nextLookup then return end
        nextLookup = os.clock() + 0.5
        local menu
        for _, candidate in ipairs(FindAllOf("UI_MainMenu_C") or {}) do
            if candidate:IsInViewport() then menu = candidate; break end
        end
        if not menu or not valid(menu.NewGameButton) then return end
        local address = menu:GetAddress()
        if setupError and setupError.address == address then return end
        if dormant and dormant.address == address then
            local canvas = menu.NewGameButton:GetParent()
            local owned, entry = {}, false
            for i=0,canvas:GetChildrenCount()-1 do
                local child = canvas:GetChildAt(i)
                local id = child:GetAddress()
                if dormant.owned[id] then
                    owned[#owned+1] = child
                    if dormant.actions[id] == "multiplayer" then entry = true end
                end
            end
            if entry then
                for index, row in ipairs(dormant.rows) do row.widget = menu[stockRows[index] or "QuitPanelButton"] end
                remove({submenu=dormant.submenu, originals=dormant.rows, added=owned})
            end
        end
        dormant, hostPicker, testSlot, hostTransport = nil, nil, nil, nil
        local s = {menu=menu, controller=controller, address=address, canvas=menu.NewGameButton:GetParent(),
            originals={}, added={}, owned={}, buttons={}, actions={}, images={}, tints={}}
        local ok, err = pcall(build, s)
        if not ok then
            pcall(remove, s)
            setupError = {address=address, text=tostring(err)}
            print("[HydroMultiplayer] Multiplayer menu setup: " .. tostring(err) .. "\n")
            return
        end
        state, setupError = s, nil
    end

    local function pressForTest(key)
        local tab=state.buttons[key]
        tab[pressed](tab)
    end

    return {
        tick=tick,
        needsTick=function() return state ~= nil or seekTitle end,
        status=function(text,percent)
            text = tostring(text or "")
            if percent then percent = math.max(0, math.min(100, percent)) end
            if text ~= message or percent ~= progress then
                message, progress = text, percent
                if state then state.dirty = true end
            end
        end,
        busy=function(value)
            value = value == true
            if value ~= busy then
                busy = value
                if state then state.dirty = true end
            end
        end,
        release=function()
            if state then remove(state) end
            state, setupError, busy, message, progress = nil, nil, false, "", nil
            dormant, hostPicker, testSlot, hostTransport = nil, nil, nil, nil
            seekTitle, nextLookup = true, 0
        end,
        testHost=function(slot)
            if not state or busy or type(slot) ~= "string" or slot == "" then return false end
            if not state.submenu then pressForTest("multiplayer") end
            if not state.submenu then return false end
            pressForTest("host")
            if not state.networkPicker then return false end
            local transport = os.getenv("HYDRONEER_STEAM_LOOPBACK_TEST") == "1" and "steam"
                or os.getenv("HYDRONEER_MENU_TEST_DIRECT") or "lan"
            pressForTest(transport)
            if not hostPicker then return false end
            testSlot = slot
            return true
        end,
        testJoin=function(invite)
            if not state or busy then return false end
            if not state.submenu then pressForTest("multiplayer") end
            if not state.submenu then return false end
            pressForTest("join")
            if not state.joining then return false end
            state.invite:SetText(FText(invite or ""))
            pressForTest("submit")
            return true
        end,
        inspect=function() return state and (state.submenu and "multiplayer" or "main") or (setupError and setupError.text) or "waiting" end,
    }
end
