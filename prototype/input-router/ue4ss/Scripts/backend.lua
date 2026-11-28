local PhysicalInput = require("physical-input")
local CompleteMoves = require("complete-moves")
local ResourceCosts = require("resource-costs")
local Recovery = require("recovery")
local ObjectPool = require("object-pool")
local LedgeProtection = require("ledge-protection")
local WeaponSwitch = require("weapon-switch")
local MoveInputs = require("move-inputs")
local MoveEquipment = require("move-equipment")
local MovePreparation = require("move-preparation")
local SnakePreparation = require("snake-preparation")
local StanceInput = require("stance-input")
local PlayerSession = require("player-session")
local Backend = {}
local BackendMethods

local function valid(value)
    if value == nil then return false end
    local ok, result = pcall(function() return value:IsValid() end)
    return ok and result == true
end

local function identity(value)
    return valid(value) and tostring(value:GetAddress()) or nil
end

local function persistent_object_path(path)
    return type(path) == "string" and path:find(":PersistentLevel",1,true) ~= nil
end

function Backend.new(config, log)
    local source = debug.getinfo(1, "S").source
    local scripts = source:sub(1, 1) == "@" and source:sub(2):match("^(.*[/\\])")
    local focus, focusError, dllPath
    if scripts then
        local modRoot = scripts:gsub("Scripts[/\\]$", "")
        dllPath = config.focus_dll or (modRoot .. "lib/pbzinput-focus.dll")
        focus, focusError = package.loadlib(dllPath, "pbz_input_is_foreground")
    end
    local instance = setmetatable({config = config, log = log or print, objects = {}, functions = {},
        missing = {}, session = nil, captured = {},
        names = {}, key_dimensions = {}, focus_probe = focus,
        physical_input = PhysicalInput.new(dllPath), generation = 0, config_generation = 0,
        state = {ready = false, gameplay = false}}, Backend)
    if not focus and config.require_foreground ~= false then
        instance.log("Foreground probe unavailable; gameplay routing stays inactive: " .. tostring(focusError))
    end
    return instance
end

function Backend:report(key, message)
    if self.missing[key] == message then return end
    self.missing[key] = message
    self.log(message)
end

function Backend:object(path, className)
    local cacheable = not persistent_object_path(path)
    local object = cacheable and self.objects[path] or nil
    if not valid(object) then
        local lookup = path
        local short = path:match("%.([^.:]+)$") or path:match("/([^/]+)$")
        if path:sub(1, 8) ~= "/Script/" and short and not path:find(".", 1, true) then
            lookup = path .. "." .. short
        end
        object = StaticFindObject(lookup)
        if not valid(object) and path:sub(1, 8) ~= "/Script/" then
            local function matches(candidate)
                if not valid(candidate) then return false end
                local found = candidate:GetFullName():gsub("^%S+ ", "")
                return found == lookup
            end
            if not className then
                if short:match("^IMC_") then className = "InputMappingContext"
                elseif short:match("^IA_") then className = "InputAction" end
            end
            if className then
                local candidate = FindObject(className, short)
                if matches(candidate) then object = candidate
                else
                    for _, item in ipairs(FindAllOf(className) or {}) do
                        if matches(item) then object = item; break end
                    end
                end
            end
        end
        if valid(object) and cacheable then self.objects[path] = object end
    end
    if not valid(object) then error("Object is not loaded: " .. path, 0) end
    return object
end

function Backend:invoke(object, path, ...)
    if self.dispatch_generation ~= nil and (self.dispatch_generation ~= self.generation
        or self.dispatch_session ~= self.session) then
        error("Player session changed during native dispatch: " .. path, 0)
    end
    if not valid(object) then error("Receiver unavailable for " .. path, 0) end
    local fn = self.functions[path]
    if not valid(fn) then
        fn = self:object(path)
        local functionClass = self:object("/Script/CoreUObject.Function")
        if not fn:IsA(functionClass) then error("Not a UFunction: " .. path, 0) end
        self.functions[path] = fn
    end
    if self.configured_functions and self.configured_functions[path] then
        local owner = fn:GetOuter()
        if not valid(owner) then error("Function owner unavailable: " .. path, 0) end
        if not object:IsA(owner) and not self:invoke(self:library("Engine.KismetSystemLibrary"),
            "/Script/Engine.KismetSystemLibrary:DoesImplementInterface", object, owner) then
            error("Function does not belong to receiver: " .. path, 0)
        end
    end
    return object:CallFunction(fn, ...)
end

function Backend:invoke_configured(object, path, ...)
    self.configured_functions = self.configured_functions or {}
    self.configured_functions[path] = true
    return self:invoke(object, path, ...)
end

function Backend:target_failures(spec, create)
    if not self.failed_targets or self.failed_config ~= self.config or self.failed_generation ~= self.generation then
        self.failed_targets, self.failed_config, self.failed_generation = setmetatable({},{__mode="k"}), self.config, self.generation
    end
    local failures = self.failed_targets[spec]
    if not failures and create then failures = {}; self.failed_targets[spec] = failures end
    return failures
end

function Backend:target_failed(spec, bindingId)
    local failures = self:target_failures(spec)
    local failure = failures and failures[bindingId or spec]
    return failure ~= nil and os.clock() < failure.retry_at
end

function Backend:fail_target(spec, failure, bindingId)
    local failures, key = self:target_failures(spec,true), bindingId or spec
    local previous, now = failures[key], os.clock()
    local attempts = previous and previous.attempts + 1 or 1
    local delay = math.min(30, 2 ^ math.min(attempts - 1, 5))
    failures[key] = {attempts=attempts, failed_at=now, retry_at=now + delay}
    self.dispatch_error = "Dispatch failed [" .. tostring(bindingId or spec.move_id or spec.tag or spec.path) .. "]: " .. tostring(failure)
    if not previous then
        self:report("dispatch:" .. tostring(spec) .. ":" .. tostring(key), self.dispatch_error .. "; automatic retry with backoff")
    end
    if spec.kind == "move" then CompleteMoves.abort(self, spec, bindingId) end
    SnakePreparation.abort(self,spec,bindingId)
end

function Backend:target_succeeded(spec, bindingId)
    local failures = self.failed_targets and self.failed_targets[spec]
    local key = bindingId or spec
    local previous = failures and failures[key]
    if not previous then return end
    local now = os.clock()
    previous.recovered_at = previous.recovered_at or now
    if now - previous.recovered_at >= 30 then
        failures[key] = nil
        if not next(failures) then self.failed_targets[spec] = nil end
    end
end

function Backend:move_rejected(spec, bindingId, reason)
    if not reason or not self.log then return end
    local identity = tostring(bindingId or spec.move_id or spec.tag)
    self:report("move-rejected:" .. tostring(spec) .. ":" .. identity .. ":" .. reason,
        "Move not activated [" .. identity .. "]: " .. reason)
end

function Backend:evaluate_binding(binding, callback)
    if self:target_failed(binding,binding.id) then return nil end
    local ok, result, allowed = xpcall(callback, debug.traceback)
    if not ok then self:fail_target(binding,result,binding.id); return nil end
    self:target_succeeded(binding,binding.id)
    return result, allowed
end

function Backend:library(name)
    return self:object("/Script/" .. name:gsub("%.", ".Default__", 1))
end

function Backend:input_subsystem(controller)
    local library = self:library("Engine.SubsystemBlueprintLibrary")
    return self:invoke(library,
        "/Script/Engine.SubsystemBlueprintLibrary:GetLocalPlayerSubSystemFromPlayerController",
        controller, self:object("/Script/EnhancedInput.EnhancedInputLocalPlayerSubsystem"))
end

function Backend:session_controller()
    if self.active_player then return self.active_player.controller end
    local direct = rawget(self, "controller")
    if direct ~= nil then return direct end
    return self.session and self.session.controller or nil
end

function Backend:session_pawn()
    if self.active_player then return self.active_player.pawn end
    local direct = rawget(self, "pawn")
    if direct ~= nil then return direct end
    return self.session and self.session.pawn or nil
end

function Backend:session_subsystem()
    if self.active_player then return self.active_player.subsystem end
    local direct = rawget(self, "subsystem")
    if direct ~= nil then return direct end
    return self.session and self.session.subsystem or nil
end

function Backend:refresh()
    local controller = self.session and self.session.controller or rawget(self, "controller")
    if not valid(controller) then
        controller = nil
        for _, candidate in ipairs(FindAllOf("PlayerController") or {}) do
            if valid(candidate) and self:invoke(candidate, "/Script/Engine.Controller:IsLocalPlayerController") then
                controller = candidate
                break
            end
        end
    end
    if not valid(controller) then
        self:invalidate_session()
        self.state = {ready = false, gameplay = false, generation = self.generation}
        return false
    end
    local pawn = self:invoke(controller, "/Script/Engine.Controller:K2_GetPawn")
    local session = self.session
    local changed = not session or session.controller_address ~= identity(controller)
        or session.pawn_address ~= identity(pawn)
    if changed or not valid(pawn) then
        local had_session = session ~= nil
        self:invalidate_session()
        if not valid(pawn) then
            self.state = {ready = false, gameplay = false, generation = self.generation}
            return false
        end
        if not had_session then self.generation = self.generation + 1 end
        ObjectPool.clear()
        self.session = PlayerSession.new(self, controller, pawn, self.generation)
        self.log("Local player changed; generation=" .. self.generation)
    end
    if not self.session:refresh(controller, pawn) then
        self:invalidate_session()
        self.state = {ready = false, gameplay = false, generation = self.generation}
        return false
    end
    local live = self.session:snapshot()
    if not live then
        self.state = {ready = false, gameplay = false, generation = self.generation}
        return false
    end
    local paused = self:invoke(self:library("Engine.GameplayStatics"),
        "/Script/Engine.GameplayStatics:IsGamePaused", controller)
    local moveIgnored = self:invoke(controller, "/Script/Engine.Controller:IsMoveInputIgnored")
    local cursor = controller.bShowMouseCursor == true
    local foreground = self.config.require_foreground == false or
        (type(self.focus_probe) == "function" and self.focus_probe(true) == true)
    local inputLayer = not self.config.unified_native or self:gameplay_input_layer()
    self.state = {ready = true, has_pawn = true, generation = self.generation,
        pawn = live.pawn, controller = live.controller, subsystem = live.subsystem,
        paused = paused == true, cursor = cursor, foreground = foreground,
        move_ignored = moveIgnored == true,
        input_layer = inputLayer,
        gameplay = paused ~= true and not cursor and foreground and inputLayer}
    LedgeProtection.update(self)
    if self.state.gameplay and self.config.enabled ~= false then
        self.released_preserving = nil
        if self.config.dynamic_capture then self:prepare_dynamic_capture() end
        self:take_capture()
        -- CommonUI can remain in Game mode while a scene interaction removes gameplay contexts.
        if self.config.unified_native and self.native_input and self.native_input.gameplay_context == false then
            self.state.gameplay = false
        end
    else
        local preserve = self.state.ready and self.config.enabled ~= false
        if self.released_preserving ~= preserve then self:release_capture(preserve) end
        if self.config.enabled ~= false and #(self.config.native_bindings or {}) > 0 then
            if not self.native_input then self.native_input = require("native-input").new(self) end
            self.native_input:prepare_overrides()
        end
    end
    if self.state.ready and self.resource_costs then self.resource_costs:update() end
    if self.state.ready and self.state.gameplay and self.config.enabled ~= false then
        SnakePreparation.update(self)
        CompleteMoves.update(self)
        MovePreparation.update(self)
        MoveEquipment.update(self)
    end
    return self.state.ready
end

function Backend:gameplay_input_layer()
    local class = self.input_router_class
    if not valid(class) then
        class = StaticFindObject("/Script/ProjectPBZ.PBZUIActionRouterBase")
        self.input_router_class = class
    end
    if not valid(class) then self:report("input-layer", "Gameplay input layer unavailable; native input retained"); return false end
    local router = self.input_router
    if not valid(router) then
        router = self:invoke(self:library("Engine.SubsystemBlueprintLibrary"),
            "/Script/Engine.SubsystemBlueprintLibrary:GetLocalPlayerSubSystemFromPlayerController", self.controller, class)
        self.input_router = router
    end
    if not valid(router) then return false end
    local mode = self:invoke(router, "/Script/ProjectPBZ.PBZUIActionRouterBase:GetActiveInputMode")
    if mode ~= 1 and mode ~= 2 then return false end
    for _, name in ipairs({"EditableText", "EditableTextBox", "MultiLineEditableText", "MultiLineEditableTextBox"}) do
        for _, widget in ipairs(ObjectPool.get(name, "/Script/UMG." .. name)) do
            if valid(widget) and (self:invoke(widget, "/Script/UMG.Widget:HasKeyboardFocus")
                or self:invoke(widget, "/Script/UMG.Widget:HasFocusedDescendants")) then return false end
        end
    end
    return true
end

function Backend:take_capture()
    if not valid(self.subsystem) then return end
    for _, entry in ipairs(self.dynamic_contexts or self.config.capture_contexts or {}) do
        local path = type(entry) == "string" and entry or entry.path
        local ok, result = pcall(function()
            local context = self:object(path)
            for removal = 1, math.max(1, type(entry) == "table" and entry.registration_count or 1) do
                local priority = {}
                if not self:invoke(self.subsystem,
                    "/Script/EnhancedInput.EnhancedInputSubsystemInterface:HasMappingContext", context, priority) then return end
                if type(priority.OutFoundPriority) ~= "number" then
                    error("HasMappingContext did not return OutFoundPriority", 0)
                end
                self:invoke(self.subsystem, "/Script/EnhancedInput.EnhancedInputSubsystemInterface:RemoveMappingContext",
                    context, {bIgnoreAllPressedKeysUntilRelease = false, bForceImmediately = true,
                        bNotifyUserSettings = false})
                local previous = self.captured[path]
                self.captured[path] = {object = context, priority = priority.OutFoundPriority,
                    removals = (previous and previous.removals or 0) + 1}
            end
        end)
        if not ok then error("Capture failed for " .. path .. ": " .. tostring(result), 0) end
    end
end

local session_state_fields = {
    "complete_move_active", "complete_move_inputs", "complete_move_pending",
    "move_equipment", "move_preparation", "move_restriction_scopes",
    "native_move_input_frame", "native_move_input_results", "native_move_inputs",
    "snake_preparation", "stance_input",
    "ledge_movement", "ledge_requested", "ledge_walk_off",
    "weapon_switch_hook", "weapon_switch_scope",
    "resource_costs", "native_input", "native_abilities",
    "input_router", "holder", "holder_action", "context_holders",
    "configured_functions", "released_preserving"
}

function Backend:clear_session_state()
    for _, field in ipairs(session_state_fields) do self[field] = nil end
    for path in pairs(self.objects) do
        if persistent_object_path(path) then self.objects[path] = nil end
    end
    self.captured = {}
    self.dynamic_config, self.dynamic_contexts = nil, nil
    self.config_generation = self.config_generation + 1
end

function Backend:discard_session_inputs()
    pcall(LedgeProtection.discard,self)
    pcall(MovePreparation.discard,self)
    pcall(CompleteMoves.discard,self)
    pcall(MoveInputs.discard,self)
    pcall(MoveEquipment.discard,self)
    pcall(SnakePreparation.discard,self)
    pcall(StanceInput.discard,self)
    if self.native_abilities then pcall(function() self.native_abilities:restore() end) end
    if self.native_input then
        if self.native_input.discard then pcall(self.native_input.discard,self.native_input)
        else pcall(function() self.native_input:restore() end) end
    end
    if self.resource_costs and self.resource_costs.discard then
        pcall(self.resource_costs.discard,self.resource_costs)
    end
    pcall(WeaponSwitch.reset,self)
    pcall(ObjectPool.clear)
end

function Backend:invalidate_session()
    local session = self.session
    if not session then return end
    self.generation = self.generation + 1
    self.state = {ready = false, gameplay = false, generation = self.generation}
    session:invalidate()
    self.session = nil
    if self.on_retire then
        local ok, failure = pcall(self.on_retire)
        if not ok then self:report("session-retire", "Player session detach failed: " .. tostring(failure)) end
    end
    self:discard_session_inputs()
    self:clear_session_state()
end

function Backend:validate_session()
    local session = self.session
    if not session or not session:validate_pawn() then
        self:invalidate_session()
        return false
    end
    return true
end

function Backend:retire()
    if self.session then
        self:invalidate_session()
        return
    end
    self.state = {ready = false, gameplay = false, generation = self.generation}
    if self.on_retire then self.on_retire() end
    self:release_capture()
    rawset(self, "controller", nil)
    rawset(self, "pawn", nil)
    rawset(self, "subsystem", nil)
    self.input_router = nil
end

function Backend:release_capture(preserveTuning)
    self.released_preserving = nil
    local failures = {}
    local function attempt(label,callback)
        local ok,failure = pcall(callback)
        if not ok then failures[#failures+1] = label..": "..tostring(failure) end
    end
    attempt("Ledge protection restore",function() LedgeProtection.reset(self) end)
    attempt("Native move input release",function() MoveInputs.reset(self) end)
    attempt("Complete move release",function() CompleteMoves.reset(self) end)
    attempt("Snake projectile release",function() SnakePreparation.reset(self) end)
    attempt("Native move effect release",function() MovePreparation.reset(self) end)
    attempt("Move equipment restore",function() MoveEquipment.reset(self) end)
    attempt("Weapon switch hook release",function() WeaponSwitch.reset(self) end)
    if self.resource_costs then
        attempt("Binding tuning release",function()
            if preserveTuning and not self.resource_costs.closed
                and not (self.resource_costs.context and self.resource_costs.context.closed) then self.resource_costs:suspend()
            else self.resource_costs:reset(); self.resource_costs = nil end
        end)
    end
    if self.native_abilities then attempt("Native ability restore",function() self.native_abilities:restore() end) end
    if self.native_input then attempt("Native input restore",function() self.native_input:restore() end) end
    local released, releaseError = true, nil
    if (next(self.captured) or self.dynamic_config) and self.on_release then released, releaseError = pcall(self.on_release) end
    attempt("Stance input restore",function() StanceInput.restore(self) end)
    local failed = {}
    if valid(self.subsystem) then
        for path, entry in pairs(self.captured) do
            if valid(entry.object) then
                local ok, err = pcall(function()
                    while entry.removals > 0 do
                        self:invoke(self.subsystem, "/Script/EnhancedInput.EnhancedInputSubsystemInterface:AddMappingContext",
                            entry.object, entry.priority, {bIgnoreAllPressedKeysUntilRelease = false,
                                bForceImmediately = true, bNotifyUserSettings = false})
                        entry.removals = entry.removals - 1
                    end
                end)
                if not ok then
                    failed[path] = entry
                    self:report("restore:" .. path, "Context restore failed: " .. tostring(err))
                end
            else failed[path] = entry end
        end
    elseif next(self.captured) then
        for path, entry in pairs(self.captured) do failed[path] = entry end
    end
    self.captured = failed
    if next(failed) then failures[#failures+1] = "Original input context restore is incomplete" end
    if not released then failures[#failures+1] = "Action release is incomplete: " .. tostring(releaseError) end
    if #failures > 0 then error(table.concat(failures,"\n"),0) end
    self:release_holder()
    if self.dynamic_config then
        self.dynamic_config, self.dynamic_contexts = nil, nil
        self.config_generation = self.config_generation + 1
    end
    self.released_preserving = preserveTuning == true
end

local function array_values(array)
    local result = {}
    array:ForEach(function(index, item) result[#result + 1] = item:get() end)
    return result
end

function Backend:hold_objects(triggers, modifiers)
    if valid(self.holder) then
        self.holder:SetPropertyValue("Triggers", triggers)
        self.holder:SetPropertyValue("Modifiers", modifiers)
        return
    end
    local actionClass = self:object("/Script/EnhancedInput.InputAction")
    local action = StaticConstructObject(actionClass, self.subsystem)
    local holder = StaticConstructObject(actionClass, self.subsystem)
    local settings = StaticConstructObject(self:object("/Script/EnhancedInput.PlayerMappableKeySettings"), action)
    if not valid(action) or not valid(holder) or not valid(settings) then
        error("Cannot create dynamic input GC holder", 0)
    end
    holder:SetPropertyValue("Triggers", triggers)
    holder:SetPropertyValue("Modifiers", modifiers)
    settings:SetPropertyValue("Metadata", holder)
    action:SetPropertyValue("PlayerMappableKeySettings", settings)
    self:invoke(self.subsystem,
        "/Script/EnhancedInput.EnhancedInputSubsystemInterface:StartContinuousInputInjectionForAction",
        action, {}, {}, {})
    self.holder, self.holder_action = holder, action
end

function Backend:release_holder()
    if valid(self.holder_action) and valid(self.subsystem) then
        self:invoke(self.subsystem,
            "/Script/EnhancedInput.EnhancedInputSubsystemInterface:StopContinuousInputInjectionForAction", self.holder_action)
    end
    for _, action in ipairs(self.context_holders or {}) do
        if valid(action) and valid(self.subsystem) then
            self:invoke(self.subsystem,
                "/Script/EnhancedInput.EnhancedInputSubsystemInterface:StopContinuousInputInjectionForAction", action)
        end
    end
    self.context_holders = nil
    self.holder, self.holder_action = nil, nil
end

function Backend:hold_contexts(contexts)
    self.context_holders = self.context_holders or {}
    for _, entry in ipairs(contexts) do
        local action = StaticConstructObject(self:object("/Script/EnhancedInput.InputAction"), self.subsystem)
        local settings = StaticConstructObject(self:object("/Script/EnhancedInput.PlayerMappableKeySettings"), action)
        if not valid(action) or not valid(settings) then error("Cannot retain mapping context", 0) end
        settings:SetPropertyValue("Metadata", self:object(entry.path))
        action:SetPropertyValue("PlayerMappableKeySettings", settings)
        self:invoke(self.subsystem,
            "/Script/EnhancedInput.EnhancedInputSubsystemInterface:StartContinuousInputInjectionForAction", action, {}, {}, {})
        self.context_holders[#self.context_holders + 1] = action
    end
end

function Backend:effective_config()
    return self.dynamic_config or self.config
end

function Backend:action_identity(spec)
    if spec.native_action_id then return spec.native_action_id end
    return identity(spec.object or self:object(spec.path, "InputAction"))
end

function Backend:pipeline_identity(spec)
    if spec.source_relation then return spec.source_relation end
    local parts = {}
    for _, item in ipairs(spec.modifier_objects or {}) do parts[#parts+1] = "m:" .. tostring(identity(item)) end
    for _, item in ipairs(spec.trigger_objects or {}) do parts[#parts+1] = "t:" .. tostring(identity(item)) end
    for _, item in ipairs(spec.modifiers or {}) do parts[#parts+1] = "m:" .. item end
    for _, item in ipairs(spec.triggers or {}) do parts[#parts+1] = "t:" .. item end
    return table.concat(parts, "|")
end

function Backend:baseline_suppressed(action, key, mappingName, overrideIndexes, actual)
    actual = actual or action:GetFullName():gsub("^%S+ ", "")
    local function path(value)
        local short = value:match("/([^/]+)$")
        return short and not short:find(".", 1, true) and value .. "." .. short or value
    end
    local device = (key:match("^Gamepad_") or key:match("^PBZ_Touchpad_")) and "gamepad" or "keyboard"
    local overrides = self.config.native_bindings or {}
    for _, candidate in ipairs(overrideIndexes or overrides) do
        local override = overrideIndexes and overrides[candidate] or candidate
        local owned = mappingName and (not override["function"] or mappingName == override["function"])
        for _, fixed in ipairs(override.fixed_keys or {}) do if not mappingName and fixed == key then owned = true end end
        if override.device == device and owned then
            for _, value in ipairs(override.actions or {}) do if path(value) == path(actual) then return true end end
        end
    end
    for _, suppression in ipairs(self.config.suppressions or {}) do
        if not suppression.key or suppression.key == key then
            if path(suppression.action) == path(actual) then return true end
        end
    end
    return false
end

local function action_path(action)
    local path = action:GetFullName():gsub("^%S+ ", "")
    return path:gsub("%.[^./]+$", "")
end

function Backend:prepare_dynamic_capture()
    if self.native_abilities or #(self.config.ability_suppressions or {}) > 0 then
        if not self.native_abilities then self.native_abilities = require("native-abilities").new(self) end
        self.native_abilities:prepare()
    end
    if not self.native_input then self.native_input = require("native-input").new(self) end
    self.native_input:prepare()
end

function Backend:reserve_inputs(reserved, snapshot)
    if self.native_input then self.native_input:apply_masks(reserved, snapshot) end
end

function Backend:release_reserved_input(key)
    if self.native_input then self.native_input.consumed[key] = nil end
end

function Backend:clone_pipeline_objects(objects)
    local result = {}
    for _, object in ipairs(objects) do
        local clone = StaticConstructObject(object:GetClass(), self.subsystem, 0, 0, 0, false, false, object)
        if not valid(clone) then error("Cannot create an independent input pipeline", 0) end
        result[#result + 1] = clone
    end
    return result
end

function Backend:reset_trigger_objects(triggers)
    if #triggers == 0 then return end
    local zero = self:object("/Script/EnhancedInput.Default__InputTriggerDown").LastValue
    for _, trigger in ipairs(triggers) do
        -- Evaluate the release locally; its result must never reach the action.
        self:invoke(trigger, "/Script/EnhancedInput.InputTrigger:UpdateState", self.controller.PlayerInput, zero, 0)
        trigger:SetPropertyValue("LastValue", zero)
    end
end

function Backend:key_dimension(key)
    if self.key_dimensions[key] then return self.key_dimensions[key] end
    local library, keyStruct = self:library("Engine.KismetInputLibrary"), {KeyName = FName(key)}
    local dimension = 1
    if self:invoke(library, "/Script/Engine.KismetInputLibrary:Key_IsAxis3D", keyStruct) then dimension = 3
    elseif self:invoke(library, "/Script/Engine.KismetInputLibrary:Key_IsAxis2D", keyStruct) then dimension = 2 end
    self.key_dimensions[key] = dimension
    return dimension
end

function Backend:context()
    local live = self.active_player or (self.session and self.session:context())
    self.state.pawn = live and live.pawn or rawget(self, "pawn")
    self.state.controller = live and live.controller or rawget(self, "controller")
    self.state.subsystem = live and live.subsystem or rawget(self, "subsystem")
    self.state.backend = self
    self.state.pawn_address = identity(self.state.pawn)
    self.state.controller_address = identity(self.state.controller)
    self.state.subsystem_address = identity(self.state.subsystem)
    if live then self.state.generation = live.generation end
    return self.state
end

function Backend:allowed(condition, context)
    if not condition then return true end
    if type(condition) == "function" then return condition(context) == true end
    if type(condition) == "string" then return context[condition] == true end
    for key, expected in pairs(condition) do
        if context[key] ~= expected then return false end
    end
    return true
end

function Backend:snapshot(keys)
    local result = {}
    if not valid(self.controller) then return result end
    local samples, seen, vectors = {}, {}, {}
    local function vector_value(key)
        if not vectors[key] then
            local name = self.names[key]
            if not name then name = FName(key); self.names[key] = name end
            vectors[key] = self:invoke(self.controller, "/Script/Engine.PlayerController:GetInputVectorKeyState", {KeyName=name})
        end
        return vectors[key]
    end
    for _, key in ipairs(keys) do samples[#samples + 1] = key; seen[key] = true end
    for key in pairs(self.native_input and self.native_input.consumed or {}) do
        if not seen[key] then samples[#samples + 1] = key end
    end
    for _, key in ipairs(samples) do
        local vectorKey, component = key:match("^(.-)@([123])$")
        if vectorKey then
            local vector = vector_value(vectorKey)
            result[key] = vector[({"X", "Y", "Z"})[tonumber(component)]]
        elseif self:key_dimension(key) > 1 then
            local vector = vector_value(key)
            result[key] = math.max(math.abs(vector.X), math.abs(vector.Y), math.abs(vector.Z))
        else
            local value = self.physical_input:sample(key)
            if value == nil then
                local fname = self.names[key]
                if not fname then fname = FName(key); self.names[key] = fname end
                local keyStruct = {KeyName = fname}
                value = self:invoke(self.controller, "/Script/Engine.PlayerController:GetInputAnalogKeyState", keyStruct)
                if value == 0 then
                    value = self:invoke(self.controller, "/Script/Engine.PlayerController:IsInputKeyDown", keyStruct) and 1 or 0
                end
            end
            result[key] = value
        end
    end
    return result
end

function Backend:time()
    return self:invoke(self:library("Engine.GameplayStatics"),
        "/Script/Engine.GameplayStatics:GetRealTimeSeconds", self.controller)
end

function Backend:receiver(spec)
    local name = spec.receiver or "pawn"
    if type(name) == "function" then return name(self, self:context()) end
    if name == "pawn" then return self.pawn end
    if name == "controller" then return self.controller end
    if name == "subsystem" then return self.subsystem end
    if name == "ability_input" then
        if self.session then return self.session:ability_input(self.active_player) end
        return self:invoke(self.pawn, "/Script/Engine.Actor:GetComponentByClass",
            self:object("/Script/SGameInputSystem.AbilityInputComponent"))
    end
    if name == "ability_system" then
        if self.session then return self.session:ability_system(self.active_player) end
        return self:invoke(self:library("GameplayAbilities.AbilitySystemBlueprintLibrary"),
            "/Script/GameplayAbilities.AbilitySystemBlueprintLibrary:GetAbilitySystemComponent", self.pawn)
    end
    return self:object(name, spec.receiver_class)
end

function Backend:argument(value, context)
    if type(value) == "function" then return value(self, context) end
    if type(value) ~= "table" then return value end
    if value.object then return self:object(value.object, value.class) end
    if value.receiver then return self:receiver(value) end
    if value.fname then return FName(value.fname) end
    if value.tag then return {TagName = FName(value.tag)} end
    if value.value then return context.value end
    if value.phase then return context.phase end
    local result = {}
    for key, item in pairs(value) do result[key] = self:argument(item, context) end
    return result
end

function Backend:object_array(paths, className)
    local result = {}
    for i, path in ipairs(paths or {}) do result[i] = self:object(path, className) end
    return result
end

function Backend:activate_with_resources(spec, bypass, callback, settings)
    return ResourceCosts.with(self,spec,bypass,callback,settings)
end

function Backend:prepare_input_settings(requests)
    if self.config.enabled == false then return end
    LedgeProtection.prepare(self, requests)
    for _,request in ipairs(requests) do
        if request.target.kind == "action" and not self:target_failed(request.target,request.binding)
            and (self.resource_costs or request.bypass_resources or ResourceCosts.tuned(request.settings)) then
            local ok, failure = xpcall(function()
                local bypass,settings,rank = request.bypass_resources,request.settings,request.rank
                if not self.resource_costs and (bypass or ResourceCosts.tuned(settings)) then
                    self.resource_costs = ResourceCosts.new(self)
                end
                if self.resource_costs then self.resource_costs:input(request.target,bypass,settings,rank) end
            end, debug.traceback)
            if not ok then self:fail_target(request.target,failure,request.binding) end
        end
    end
end

function Backend:prepare_move_inputs(requests)
    MoveInputs.prepare(self,requests)
end
function Backend:prepare_stance_inputs(requests)
    StanceInput.prepare(self,requests)
end
function Backend:reset_move_inputs()
    MoveInputs.reset(self)
end

function Backend:recover_input(spec,value)
    if self.resource_costs and (spec.kind == "move" or spec.kind == "ability"
        or spec.kind == "action" and Recovery.input_action(self.config,spec.path)) then
        if spec.native_continuous and (not spec.recovery_pipeline
            or not self.resource_costs.context:input_active(self,spec,value)) then return end
        self.resource_costs:recover(true)
    end
end

function Backend:dispatch(spec, phase, value, bindingId, bypass, settings, nativePrepared)
    if not self.session and spec.kind == "action" and phase == "canceled"
        and (not valid(self.controller) or not valid(self.subsystem)) then return true end
    if self.config.enabled == false or not self.state.ready then return false end
    local releasing = phase == "completed" or phase == "canceled"
    if self.session and not self.session:assert_current() then
        self.state.ready, self.state.gameplay = false, false
        self.dispatch_error = "Player session changed during input dispatch"
        if releasing then return true, false end
        return false, self.dispatch_error
    end
    local dispatch_session, dispatch_generation = self.session, self.session and self.session.generation
    local request_spec = spec.request_spec or spec
    if not releasing and self:target_failed(request_spec, bindingId) then return true, false end
    local previous_player = self.active_player
    self.active_player = self.session and self.session:snapshot() or previous_player
    if (spec.native_hold_inputs or spec.native_hold_variants) and not nativePrepared then
        local previous_dispatch_generation, previous_dispatch_session = self.dispatch_generation, self.dispatch_session
        self.dispatch_generation, self.dispatch_session = dispatch_generation, dispatch_session
        local ok,accepted,result,reason = xpcall(function()
            return MoveInputs.dispatch(self,spec,phase,value,bindingId,bypass,settings)
        end,debug.traceback)
        self.dispatch_generation, self.dispatch_session = previous_dispatch_generation, previous_dispatch_session
        self.active_player = previous_player
        if dispatch_session and (self.session ~= dispatch_session
            or self.session.generation ~= dispatch_generation) then return true,false end
        if not ok then self:fail_target(request_spec,accepted,bindingId); return false,accepted end
        if result == false then self:move_rejected(request_spec,bindingId,reason) end
        return accepted,result,reason
    end
    local preparation
    local previous_dispatch_generation, previous_dispatch_session = self.dispatch_generation, self.dispatch_session
    self.dispatch_generation, self.dispatch_session = dispatch_generation, dispatch_session
    local ok, result, reason = xpcall(function()
        if not releasing then
            self:recover_input(spec,value)
            local prepared, rejection = MoveEquipment.prepare(self,spec,settings)
            if not prepared then return false, rejection end
            preparation, rejection = MovePreparation.begin(self,spec,settings,bindingId)
            if not preparation then return false,rejection end
        end
        local handled,rejection = SnakePreparation.prepare(self,spec,phase,value,bindingId,bypass,settings)
        if handled ~= nil then return handled,rejection end
        if spec.kind == "action" then
            if (self.resource_costs or bypass or ResourceCosts.tuned(settings)) and phase ~= "completed" and phase ~= "canceled" then
                if not self.resource_costs then self.resource_costs = ResourceCosts.new(self) end
                self.resource_costs:input(spec,bypass,settings)
            end
            local canceled = phase == "canceled"
            if canceled and spec.source_relation then self:reset_trigger_objects(spec.trigger_objects or {}) end
            local vector = (phase == "completed" or canceled) and {X = 0, Y = 0, Z = 0}
                or {X = value and (value.x or value.X) or 1,
                    Y = value and (value.y or value.Y) or 0,
                    Z = value and (value.z or value.Z) or 0}
            return self:invoke(self.subsystem,
                "/Script/EnhancedInput.EnhancedInputSubsystemInterface:InjectInputVectorForAction",
                spec.object or self:object(spec.path, "InputAction"), vector,
                canceled and {} or spec.modifier_objects or self:object_array(spec.modifiers, "InputModifier"),
                canceled and {} or spec.trigger_objects or self:object_array(spec.triggers, "InputTrigger"))
        end
        if phase == "completed" then return true end
        if spec.kind == "scheme" then
            if phase == "triggered" and self.request_scheme then return self.request_scheme(spec.scheme, bindingId) end
            return true
        end
        if spec.kind == "mapping" then return true end
        if spec.kind == "move" then
            self.configured_functions = self.configured_functions or {}
            if spec.entry_point then self.configured_functions[spec.entry_point] = true end
            local variable = spec.entry_when and spec.entry_when.object_variable
            if variable then
                self.configured_functions[variable.getter] = true
                if variable.status_getter then self.configured_functions[variable.status_getter] = true end
            end
            return CompleteMoves.dispatch(self, spec, phase, bypass,settings,bindingId)
        end
        if spec.kind == "lua" then
            return spec.run(self, {phase = phase, value = value, binding = bindingId,
                state = self:context()})
        end
        if spec.kind == "ability" then
            local component = self:receiver({receiver = "ability_input"})
            local method = spec.force and "ForceActivateExternalActionAbilityByTag"
                or "TryActivateExternalActionAbilityInterruptLowerByTag"
            local activated = self:activate_with_resources(spec,bypass,function()
                return WeaponSwitch.with(self,spec,function()
                    return self:invoke(component, "/Script/SGameInputSystem.AbilityInputComponent:" .. method,
                        {TagName = FName(spec.tag)},
                        self:object(spec.input_action or "/PBZDeflectSystem/Input/IA_Dodge.IA_Dodge"), spec.priority or -5)
                end)
            end,settings)
            if activated == false then return false, "Native ability activation refused: " .. spec.tag end
            return activated
        end
        if spec.kind == "event" then
            local tag = {TagName = FName(spec.tag)}
            local payload = self:argument(spec.payload or {}, {value = value, phase = phase})
            payload.EventTag = tag
            payload.Instigator = payload.Instigator or self.pawn
            payload.Target = payload.Target or self.pawn
            payload.EventMagnitude = payload.EventMagnitude or (value and value.x) or 1
            return self:invoke(self:library("GameplayAbilities.AbilitySystemBlueprintLibrary"),
                "/Script/GameplayAbilities.AbilitySystemBlueprintLibrary:SendGameplayEventToActor",
                self.pawn, tag, payload)
        end
        if spec.kind == "function" then
            local arguments = {}
            for i, item in ipairs(spec.args or {}) do
                arguments[i] = self:argument(item, {value = value, phase = phase})
            end
            return self:invoke_configured(self:receiver(spec), spec.path, table.unpack(arguments, 1, #arguments))
        end
        if spec.kind == "property" then
            local receiver = self:receiver(spec)
            if not valid(receiver) then error("Property receiver unavailable", 0) end
            receiver:SetPropertyValue(spec.property, self:argument(spec.value, {value = value, phase = phase}))
            return true
        end
        error("Unsupported target kind: " .. tostring(spec.kind), 0)
    end, debug.traceback)
    self.dispatch_generation, self.dispatch_session = previous_dispatch_generation, previous_dispatch_session
    self.active_player = previous_player
    if dispatch_session and (self.session ~= dispatch_session
        or self.session.generation ~= dispatch_generation) then return true,false end
    local cleaned,cleanup = pcall(MovePreparation.finish,self,preparation,ok and result ~= false)
    if not cleaned then
        result = (ok and "" or tostring(result).."\n")..tostring(cleanup)
        ok = false
    end
    if not ok then
        if spec.kind == "action" then
            -- Releases must complete before this pipeline can be isolated or retried.
            if releasing then self.dispatch_error = tostring(result); return false, result end
            local released = self:dispatch(spec, "canceled", {x=0,y=0,z=0}, bindingId)
            if not released then return false, result end
        end
        self:fail_target(request_spec, result, bindingId)
        if spec.kind == "action" then return true, false end
    elseif not releasing and result == false and (spec.kind == "move" or spec.kind == "ability") then
        self:move_rejected(request_spec,bindingId,reason)
    elseif not releasing then
        self:target_succeeded(request_spec,bindingId)
    end
    return ok, result, reason
end

function Backend:scheme_notice(name)
    local ok, err = pcall(function()
        self:invoke(self:library("Engine.KismetSystemLibrary"), "/Script/Engine.KismetSystemLibrary:PrintString",
            self.controller, tostring(name), true, false, {R=.76,G=.60,B=1,A=1}, 2, FName("PBZKeyForgeScheme"))
    end)
    if not ok then self:report("scheme-notice", tostring(err)) end
end

function Backend:shutdown(preserveTuning)
    self:release_capture(preserveTuning)
end

BackendMethods = Backend
Backend.__index = function(self, key)
    if key == "controller" then return self:session_controller() end
    if key == "pawn" then return self:session_pawn() end
    if key == "subsystem" then return self:session_subsystem() end
    return BackendMethods[key]
end

return Backend
