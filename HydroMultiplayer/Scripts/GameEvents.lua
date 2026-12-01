-- UE4SS 3.0.1 retains the *registering* Lua state for these two callback
-- APIs. Install their forwarding functions while main.lua is loading, so a
-- later BeginPlay or Blueprint event never targets a finished game-thread job.
local events = {hasBeginPlay = type(RegisterBeginPlayPostHook) == "function"}
local handlers = {}
local quitEvents = {
    "BndEvt__MainMenuConfirmButton_K2Node_ComponentBoundEvent_6_OnButtonClickedEvent__DelegateSignature",
    "BndEvt__UI_EscMenu_SkipSaveConfirmButton_K2Node_ComponentBoundEvent_9_OnButtonClickedEvent__DelegateSignature",
    "BndEvt__UI_EscMenu_DesktopConfirmButton_K2Node_ComponentBoundEvent_20_OnButtonClickedEvent__DelegateSignature",
}

local function forward(key)
    return function(...)
        local handler = handlers[key]
        if handler then return handler(...) end
    end
end

if events.hasBeginPlay then RegisterBeginPlayPostHook(forward("beginPlay")) end
RegisterCustomEvent("ReceiveDestroyed", forward("destroyed"))
RegisterCustomEvent("UpdateTargetCharacterStyle", forward("styleChanged"))
for _, name in ipairs(quitEvents) do RegisterCustomEvent(name, forward("leaveGame")) end

function events.onBeginPlay(handler) handlers.beginPlay = handler end
function events.onDestroyed(handler) handlers.destroyed = handler end
function events.onStyleChanged(handler) handlers.styleChanged = handler end
function events.onLeaveGame(handler) handlers.leaveGame = handler end
function events.clear() handlers = {} end

return events
