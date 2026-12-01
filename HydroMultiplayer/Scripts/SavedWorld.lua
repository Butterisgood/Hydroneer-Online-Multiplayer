-- Drive the stock save picker one native action at a time. Passing loaded=true
-- only observes the world that the player has already chosen to open.
return function(slot,creative,expectCreative,publish,loaded,clearResources)
    local loadPhase=loaded and "loading" or "menu"
    local lastState
    local gameplay=StaticFindObject("/Script/Engine.Default__GameplayStatics")
    local saves=StaticFindObject("/Script/EasyMultiSave.Default__EMSFunctionLibrary")
    return function(c)
        if not slot then return end
        if loadPhase=="menu" then
            local menu=FindFirstOf("UI_MainMenu_C")
            if not menu or not menu:IsValid() or not menu:IsInViewport() then return end
            if creative then
                -- This is the native "start without replaying tutorial" button.
                menu:BndEvt__UI_MainMenu_ButtonNewGameConfirm_K2Node_ComponentBoundEvent_23_OnButtonClickedEvent__DelegateSignature()
                loadPhase="create"
            else
                menu:BndEvt__UI_MainMenu_ContinueButton_1_K2Node_ComponentBoundEvent_14_OnButtonClickedEvent__DelegateSignature()
                loadPhase="select"
            end
        elseif loadPhase=="create" then
            local form=FindFirstOf("UI_Menu_NewGame_C")
            if not form or not form:IsValid() or not form:IsInViewport() then return end
            form.NewGameText:SetText(FText(slot))
            form.CreativeCheckBox:SetIsChecked(true)
            form.CloudSaveCheckBox:SetIsChecked(false)
            loadPhase="loading"
            publish("load-status.txt","Creating "..slot)
            form:BndEvt__NewGameConfirmButton_K2Node_ComponentBoundEvent_10_OnButtonClickedEvent__DelegateSignature()
        elseif loadPhase=="select" then
            local manager=FindFirstOf("UI_Menu_SaveManager_C")
            if not manager or not manager:IsValid() or not manager:IsInViewport() then return end
            local entries=manager.ScrollBox_0
            for i=0,entries:GetChildrenCount()-1 do
                local entry=entries:GetChildAt(i)
                local v=entry.SaveName
                local ok,name=pcall(function() return v:GetText():ToString() end)
                if not ok then ok,name=pcall(function() return v:ToString() end) end
                if not ok then name=tostring(v) end
                if name==slot then
                    entry:BndEvt__UI_SaveEntry_Button_0_K2Node_ComponentBoundEvent_0_OnButtonClickedEvent__DelegateSignature()
                    loadPhase="play"
                    return
                end
                publish("load-status.txt","Looking for "..slot..", saw "..tostring(name))
            end
        elseif loadPhase=="play" then
            local manager=FindFirstOf("UI_Menu_SaveManager_C")
            if not manager or not manager:IsValid() or not manager:IsInViewport() then return end
            local selected=manager.CurrentSelectedSave
            if (type(selected)=="string" and selected or selected:ToString())~=slot then return end
            if expectCreative then manager.CheckboxCreative:SetIsChecked(true) end
            if clearResources then manager.CheckboxResourceClearer:SetIsChecked(true) end
            loadPhase="loading"
            publish("load-status.txt","Loading "..slot)
            manager:BndEvt__UI_Menu_SaveManager_H_ButtonMetal2_C_1_K2Node_ComponentBoundEvent_8_OnButtonPressedEvent__DelegateSignature()
        elseif loadPhase=="loading" then
            local pawn=c.Pawn
            -- The base game's title and playable map share a UWorld.
            local gm=gameplay:GetGameMode(c)
            local entered=gm and gm:IsValid() and gm["InGame?"]==true
            local saving=saves and saves:IsValid() and saves:IsSavingOrLoading(c)
            if os.getenv("HYDRONEER_MENU_TEST")=="1" then
                local state=string.format("inGame=%s loading=%s hud=%s save=%s pawn=%s",tostring(entered),tostring(saving),tostring(c.HUD:IsValid()),tostring(c.SaveEnabled),tostring(pawn:IsValid()))
                if state~=lastState then publish("friend-travel.txt",state); lastState=state end
            end
            if entered and not saving and c.HUD:IsValid() and c.SaveEnabled and pawn:IsValid() then
                if expectCreative and not c["IsCreativeMode?"] then return end
                for _,ems in ipairs(FindAllOf("EMSObject") or {}) do
                    if ems:IsValid() and ems.World:IsValid() and ems.World:GetAddress()==c:GetWorld():GetAddress() then
                        local name=ems.CurrentSaveGameName
                        name=type(name)=="string" and name or name:ToString()
                        if name~="" then
                            if os.getenv("HYDRONEER_MENU_TEST")=="1" then publish("friend-active-save.txt",name) end
                            if name~=slot then return end
                        end
                    end
                end
                publish("world-mode.txt",c["IsCreativeMode?"] and "creative" or "normal")
                publish("load-status.txt","Ready "..slot)
                return true
            end
        end
    end
end
