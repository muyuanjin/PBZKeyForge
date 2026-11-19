local Recovery = {}
local ability = "/Script/LegoAbility.LegoAbility:"
local animation = "/Script/Engine.AnimInstance:"
local function valid(value) return value and value:IsValid() end

local recovery_inputs = {
    ["/PBZDeflectSystem/Input/IA_Deflect"] = true,
    ["/PBZDeflectSystem/Input/IA_Dodge"] = true,
    ["/PBZDeflectSystem/Input/IA_DodgeHold"] = true,
    ["/PBZDeflectSystem/Input/IA_PerfectDodge"] = true,
    ["/PBZDeflectSystem/Input/IA_Stance"] = true,
    ["/PBZInput/InputActions/IA_AttackH_Hold"] = true,
    ["/PBZInput/InputActions/IA_AttackH_Press"] = true,
    ["/PBZInput/InputActions/IA_AttackH_PressLong"] = true,
    ["/PBZInput/InputActions/IA_AttackL_Hold"] = true,
    ["/PBZInput/InputActions/IA_AttackL_Press"] = true,
    ["/PBZInput/InputActions/IA_AttackL_PressLong"] = true,
    ["/PBZInput/InputActions/IA_CombatArt"] = true,
    ["/PBZInput/InputActions/IA_CombatArt_Hold"] = true,
    ["/PBZInput/InputActions/IA_Execution"] = true,
    ["/PBZInput/InputActions/IA_Jump"] = true,
    ["/PBZInput/InputActions/IA_ShachiAbility"] = true,
    ["/PBZInput/InputActions/IA_ShachiAbility_Hold"] = true,
    ["/PBZInput/InputActions/IA_ShachiAbility_LongPress"] = true,
    ["/SGameLocomotionDriver/Input/IA_KeyboardMoveInput"] = true,
    ["/SGameLocomotionDriver/Input/IA_JoystickMoveInput"] = true,
    ["/SGameLocomotionDriver/Input/IA_Sprint"] = true,
}

function Recovery.input_action(config,path)
    path = (path or ""):gsub("%.[^./]+$","")
    return recovery_inputs[path] == true or (config.resource_inputs or {})[path] ~= nil
end

function Recovery.ready(costs,state)
    if not state.recovery_mode or state.recovery_mode == "native" or not valid(state.instance)
        or not state.instance:GetPropertyValue("bIsActive") then return end
    if state.recovery_supported == nil then
        state.recovery_supported = state.instance:IsA(costs.backend:object("/Script/LegoAbility.LegoAbility"))
            and state.instance:IsA(costs.backend:object("/MagCombatAbilities/Abilities/BP_ActionAbilityBase.BP_ActionAbilityBase_C"))
    end
    if not state.recovery_supported then return end
    local task = costs.backend:invoke(state.instance,ability.."GetPlayTimelineTask")
    if not valid(task) then return end
    local timeline = task:GetPropertyValue("Timeline")
    local window = costs:timeline_window(state,task,timeline,true)
    if not window or not window.recovery_safe then return end
    local boundary = window.recovery_safe
    local selected = costs:timeline_window(state,task,timeline,false)
    for _,phase in ipairs(window.phases or {}) do
        if selected and selected.entry_time == phase.entry_time and selected.attack_end == phase.attack_end then
            boundary = phase.recovery_safe
            break
        end
    end
    -- Passing the boundary ensures events at that exact timestamp have run.
    local time = task:GetPropertyValue("CurrentTime")
    if time <= boundary + (state.recovery_delay or .15) then return end
    return window
end

function Recovery.finish(costs,state,window)
    local backend = costs.backend
    local task = backend:invoke(state.instance,ability.."GetPlayTimelineTask")
    local mesh = valid(backend.pawn) and backend.pawn:GetPropertyValue("Mesh")
    if valid(mesh) and #(window.montages or {}) > 0 then
        local anim = backend:invoke(mesh,"/Script/Engine.SkeletalMeshComponent:GetAnimInstance")
        local montage = valid(anim) and backend:invoke(anim,animation.."GetCurrentActiveMontage")
        if valid(montage) then
            local path = montage:GetFullName():gsub("^%S+ ",""):gsub("%.[^./]+$","")
            for _, expected in ipairs(window.montages) do
                if path == expected then
                    backend:invoke(anim,animation.."Montage_Stop",state.recovery_blend or .15,montage)
                    break
                end
            end
        end
    end
    -- Normal completion runs timeline action end callbacks, including the
    -- special-performance interrupt scope, and preserves launched projectiles.
    local current = backend:invoke(state.instance,ability.."GetPlayTimelineTask")
    if state.instance:GetPropertyValue("bIsActive") and valid(current) and valid(task)
        and current:GetAddress() == task:GetAddress() then
        backend:invoke(state.instance,"/MagCombatAbilities/Abilities/BP_ActionAbilityBase.BP_ActionAbilityBase_C:Move Cancel Ability")
    end
    local address = state.instance:GetAddress()
    if costs.instances[address] == state and not state.instance:GetPropertyValue("bIsActive") then costs:restore(address) end
end

function Recovery.request(costs,input)
    if costs.recovery_finishing then return end
    costs.recovery_finishing = true
    local ok,failure = pcall(function()
        local pending
        for _,state in pairs(costs.instances) do
            if state.recovery_mode == "auto" or input and state.recovery_mode == "input" then
                local window = Recovery.ready(costs,state)
                if window then pending=pending or {}; pending[#pending+1] = {state,window} end
            end
        end
        if pending then for _,entry in ipairs(pending) do Recovery.finish(costs,entry[1],entry[2]) end end
    end)
    costs.recovery_finishing = nil
    if not ok then error(failure,0) end
end

return Recovery
