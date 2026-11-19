package.path = "prototype/input-router/ue4ss/Scripts/?.lua;" .. package.path
local Router, Backend, Moves = require("router"), require("backend"), require("complete-moves")
local Costs = require("resource-costs")
local armor,invincible = "CharacterState.Hitreact.Endure.Stand.Ultimate","CharacterState.Stand.Invulnerable.Debug"
local directory = os.getenv("PBZ_DRAGON_CONFIG") or "dist/yanyue-dragon/check"
local checks, address = 0, 0
local function check(value, message) assert(value,message); checks=checks+1 end
function FName(value) return {ToString=function() return value end} end
local function object(properties)
    address=address+1
    local id=address
    local value=properties or {}
    function value:IsValid() return not self.invalid end
    function value:GetAddress() return id end
    function value:GetPropertyValue(name) return self[name] end
    return value
end
for _,device in ipairs({"keyboard","pad"}) do
    local config=dofile(directory .. "/dragon-" .. device .. ".lua")
    local target
    for _,spec in pairs(config.targets) do target=spec end
    local effect=target.state_effect
    check(target.move_id=="move:Weapon.YanYueDao.AzureDragon" and effect.applyTime>0.5 and effect.applyTime<0.55,
        "The compiled recipe must use the native glaive startup timing")
    local function fixture()
        local asc,mesh,anim,montage,nativeEffect,weapons=object(),object(),object(),object(),object(),object()
        local library=object()
        local backend=setmetatable({config={},state={ready=true},generation=1,applications=0,plays=0,stops=0,
            tags={["Weapon.Type.YanYueDao"]=1,["CharacterState.Space.Ground"]=1},armed=false},Backend)
        backend.pawn=object({Mesh=mesh})
        function backend:receiver(spec) check(spec.receiver=="ability_system","Use the player's ASC");return asc end
        function backend:object(path)
            if path=="/Script/SGameUtils.Default__AbilityUtils" then return library end
            if path==effect.montage then return montage end
            if path==effect.effectClass then return nativeEffect end
            check(path=="/Script/SGameCombatSystem.CharacterWeaponsComponent","Only native cast resources may load")
            return weapons
        end
        function backend:invoke(owner,path,...)
            local args={...}
            if path=="/Script/GameplayAbilities.AbilitySystemComponent:GetGameplayTagCount" then
                check(owner==asc,"Check the current player's tags")
                return self.tags[args[1].TagName:ToString()] or 0
            elseif path=="/Script/SGameUtils.AbilityUtils:AddLooseGameplayTagForSystem"
                or path=="/Script/SGameUtils.AbilityUtils:RemoveLooseGameplayTagForSystem" then
                check(owner==library and args[1]==asc and args[3]==false,"Protection must use the original ASC and native tag-count API")
                local tag=args[2].TagName:ToString()
                check(tag==armor or tag==invincible,"Only the selected protection tags may change")
                local adding=path:find(":Add",1,true)~=nil
                self.protection_writes=(self.protection_writes or 0)+1
                if adding and self.reject_protection and self.protection_writes==2 then error("tag setup failed") end
                self.tags[tag]=(self.tags[tag] or 0)+(adding and 1 or -1)
            elseif path=="/Script/Engine.SkeletalMeshComponent:GetAnimInstance" then
                check(owner==mesh,"Use the current player's mesh");return anim
            elseif path=="/Script/Engine.Actor:GetComponentByClass" then
                check(owner==self.pawn and args[1]==weapons,"Arm the player's actual weapon component");return weapons
            elseif path=="/Script/SGameCombatSystem.CharacterWeaponsComponent:IsArmed" then
                check(owner==weapons and args[1].TagName:ToString()=="Weapon.Slot.Main","Inspect the main weapon slot");return self.armed
            elseif path=="/Script/SGameCombatSystem.CharacterWeaponsComponent:SetArmed" then
                check(owner==weapons and args[2]==true,"Draw the equipped glaive for the gesture");self.armed=true
            elseif path=="/Script/Engine.AnimInstance:GetCurrentActiveMontage" then
                check(owner==anim,"Inspect the same animation instance");return self.current
            elseif path=="/Script/Engine.AnimInstance:Montage_Play" then
                check(owner==anim and args[1]==montage and args[2]>0 and args[3]==0 and args[4]==0 and args[5]==false,
                    "Play the native montage forward without stopping other montages")
                self.plays=self.plays+1
                if self.reject_animation then return 0 end
                self.current,self.position,self.playing=montage,0,true
                self.rate=args[2]
                return 6.533333
            elseif path=="/Script/Engine.AnimInstance:Montage_SetPosition" then
                check(owner==anim and args[1]==montage and args[2]==effect.applyTime,
                    "Reverse from the exact gesture endpoint without continuing into the attack")
                self.position=args[2]
            elseif path=="/Script/Engine.AnimInstance:Montage_SetPlayRate" then
                check(owner==anim and args[1]==montage,"Adjust only this cast's montage")
                self.rate=args[2]
            elseif path=="/Script/Engine.AnimInstance:Montage_GetPosition" then
                check(owner==anim and args[1]==montage,"Use montage progress instead of a wall-clock delay");return self.position
            elseif path=="/Script/Engine.AnimInstance:Montage_IsPlaying" then
                check(owner==anim and args[1]==montage,"Verify the gesture is still playing");return self.playing
            elseif path=="/Script/Engine.AnimInstance:Montage_Stop" then
                check(owner==anim and args[1]>0 and args[2]==montage,"Blend out only this gesture")
                self.blend=args[1]
                self.stops=self.stops+1;self.current=nil;self.playing=false
            else error("State cast must not activate an attack or restart a passive: " .. path) end
        end
        function backend:report() end
        function backend:fail_target(spec,failure,id)
            check(spec==target,"Report the binding that owns the cast");self.failure=failure
        end
        backend.resource_costs=setmetatable({backend=backend,generation=1,instances={},inputs={},transfers={},hooks={},context={reset=function() end,apply_effect_self=function(_,component,class,level)
            check(component==asc and class==nativeEffect and level==1,"Apply the complete original effect to self")
            backend.applications=backend.applications+1
            if backend.throw_effect then error("effect bridge failed") end
            if not backend.refuse_effect then backend.tags[effect.qualificationTag]=1 end
            return {Handle=backend.applications}
        end}},Costs)
        return backend,asc,anim,montage,nativeEffect
    end
    local backend=fixture()
    local router=Router.new(config,backend)
    local key=config.bindings[1].keys[1]
    router:step(0,{[key]=1})
    check(backend.plays==1 and backend.applications==0 and backend.armed,"A press must draw the glaive and begin a visible gesture before granting the buff")
    check(backend.tags[armor]==1 and backend.tags[invincible]==1,"Compiled keyboard/controller bindings must protect startup")
    router:step(.05,{[key]=1});router:step(.1,{[key]=1})
    check(backend.plays==1 and backend.applications==0,"Held requests must not restart or skip the gesture")
    check(Moves.dispatch(backend,target,"triggered",false,nil,"other-key") and backend.plays==1,"Multiple keys must share the current cast")
    backend.position=effect.applyTime-.01;Moves.update(backend)
    check(backend.applications==0 and backend.stops==0,"The state must wait for the end of the native startup")
    router:step(.15,{})
    check(backend.complete_move_state_cast~=nil,"A single press must finish its gesture after key release")
    check(backend.tags[armor]==1 and backend.tags[invincible]==1 and backend.protection_writes==2,"Key release and repeated sources must preserve only the original cast's protection counts")
    backend.position=effect.applyTime+.02;Moves.update(backend)
    check(backend.applications==1 and backend.stops==0 and backend.complete_move_state_cast.recovering
        and backend.position==effect.applyTime and backend.rate<0,
        "Apply the state at the turnaround, then reverse the gesture without stopping it")
    local turnRate=backend.rate
    check(backend.tags[armor]==1 and backend.tags[invincible]==1,"Both protections must continue through reverse recovery")
    router:step(.2,{[key]=1});Moves.update(backend)
    check(backend.plays==1 and backend.applications==1 and backend.stops==0,"Held requests must preserve the full recovery")
    backend.tags[effect.qualificationTag]=nil
    backend.position=effect.applyTime*.5;Moves.update(backend)
    check(backend.rate<turnRate and backend.applications==1,"Recovery must accelerate after the turnaround without reapplying a consumed buff")
    router:step(.21,{[key]=1})
    check(backend.plays==1,"A consumed buff must not restart the gesture while it is still recovering")
    backend.position=effect.applyTime*.01;Moves.update(backend)
    check(backend.rate>turnRate*1.1 and backend.rate<0,"Recovery must slow down again near the starting pose")
    backend.position=0;Moves.update(backend)
    check(backend.stops==1 and not backend.complete_move_state_cast,"Only finish the gesture after it returns to its starting pose")
    check(backend.tags[armor]==0 and backend.tags[invincible]==0,"Normal completion must release both protection counts")
    check(math.abs(backend.blend-effect.blendOut/config.bindings[1].recovery_speed)<.00001,
        "The final blend must follow this binding's recovery multiplier")
    backend.tags[effect.qualificationTag]=1
    Moves.reset(backend)
    check(backend.tags[effect.qualificationTag]==1,"Reset after success must preserve the original effect lifecycle")
    backend.tags[effect.qualificationTag]=nil
    router:step(.25,{[key]=1})
    check(backend.plays==2 and backend.applications==1,"After native consumption, a held request must begin a new cast")
    Moves.reset(backend)
    check(backend.stops==2 and not backend.complete_move_state_cast and backend.applications==1,"Reset must cancel an unfinished gesture without a buff")

    local function timed_cast(settings)
        local value=fixture()
        check(Moves.dispatch(value,target,"triggered",false,settings),"The speed fixture must begin normally")
        local dt,elapsed,applied=.001,0,nil
        while value.complete_move_state_cast and elapsed<20 do
            value.position=value.position+value.rate*dt
            elapsed=elapsed+dt
            Moves.update(value)
            if value.applications==1 and not applied then applied=elapsed end
        end
        check(applied and not value.complete_move_state_cast and value.applications==1,"Both motion phases must finish with one application")
        return applied,elapsed-applied
    end
    local startup,recovery=timed_cast(nil)
    local fastStartup,slowRecovery=timed_cast({startup_speed=2,recovery_speed=.5})
    check(math.abs(fastStartup/startup-.5)<.02 and math.abs(slowRecovery/recovery-2)<.02,
        "Startup and recovery multipliers must independently scale the real motion durations")
    local slowStartup,fastRecovery=timed_cast({startup_speed=.5,recovery_speed=2})
    check(math.abs(slowStartup/startup-2)<.02 and math.abs(fastRecovery/recovery-.5)<.02,
        "Changing one phase's speed must not transfer to the other phase")
    for _,settings in ipairs({{startup_speed=.1,recovery_speed=10},{startup_speed=10,recovery_speed=.1}}) do
        timed_cast(settings)
    end
    backend=fixture();Moves.dispatch(backend,target,"triggered")
    local initialRate=backend.rate
    backend.position=effect.applyTime*.5;Moves.update(backend)
    local middleRate=backend.rate
    backend.position=effect.applyTime*.99;Moves.update(backend)
    check(middleRate>initialRate*2 and backend.rate<middleRate*.6 and backend.rate>0,
        "Startup must accelerate in the middle and slow near the turnaround")
    backend.position=effect.applyTime;Moves.update(backend)
    local replacement=object();backend.current=replacement
    Moves.update(backend)
    check(not backend.complete_move_state_cast and backend.current==replacement and backend.stops==0
        and backend.tags[effect.qualificationTag]==1,"An attack interrupting recovery must continue and preserve the applied state")
    backend=fixture();Moves.dispatch(backend,target,"triggered")
    backend.position=effect.applyTime;Moves.update(backend);Moves.reset(backend)
    check(not backend.complete_move_state_cast and backend.stops==1 and backend.tags[effect.qualificationTag]==1,
        "Reset during recovery must release the gesture while preserving the applied state")

    for _,reason in ipairs({"air","weapon","action","movement","montage"}) do
        backend=fixture()
        if reason=="air" then backend.tags["CharacterState.Space.Ground"]=nil
        elseif reason=="weapon" then backend.tags["Weapon.Type.YanYueDao"]=nil
        elseif reason=="action" then backend.tags["CharacterState.Action.Phase"]=1
        elseif reason=="movement" then backend.state.move_ignored=true
        else backend.current=object() end
        check(not Moves.dispatch(backend,target,"triggered",true,{restriction_bypasses={"equipment","space","predecessor"}})
            and backend.plays==0 and backend.applications==0,"A cast cannot override native qualification: " .. reason)
    end
    for _,reason in ipairs({"air","weapon","action","movement","montage","ended","generation"}) do
        backend=fixture();Moves.dispatch(backend,target,"triggered",false,{super_armor=true,invincible=true})
        local replacement=object()
        if reason=="air" then backend.tags["CharacterState.Space.Ground"]=nil
        elseif reason=="weapon" then backend.tags["Weapon.Type.YanYueDao"]=nil
        elseif reason=="action" then backend.tags["CharacterState.Action.Phase"]=1
        elseif reason=="movement" then backend.state.move_ignored=true
        elseif reason=="montage" then backend.current=replacement
        elseif reason=="ended" then backend.playing=false
        else backend.generation=2 end
        backend.position=effect.applyTime+.1;Moves.update(backend)
        check(backend.applications==0 and not backend.complete_move_state_cast,"Interrupted preparation must never grant the buff: " .. reason)
        check(backend.tags[armor]==0 and backend.tags[invincible]==0,"Interrupted preparation must release both protections: " .. reason)
        if reason=="montage" or reason=="action" or reason=="generation" then
            check(backend.stops==0,"Cleanup must not stop another action or a stale player's montage")
        end
        if reason=="montage" then check(backend.current==replacement,"The replacing attack montage must continue") end
    end
    for _,reason in ipairs({"refused","error"}) do
        backend=fixture();Moves.dispatch(backend,target,"triggered",false,{super_armor=true,invincible=true})
        backend.refuse_effect=reason=="refused";backend.throw_effect=reason=="error"
        backend.position=effect.applyTime;Moves.update(backend)
        check(backend.failure and backend.stops==1 and not backend.complete_move_state_cast,"Effect failure must clean the gesture and report rejection")
        check(backend.tags[armor]==0 and backend.tags[invincible]==0,"Effect failure must release protection")
        backend.refuse_effect=false;backend.throw_effect=false
        check(Moves.dispatch(backend,target,"triggered") and backend.plays==2,"A failed cast must remain retryable")
    end
    backend=fixture();backend.reject_animation=true
    check(not Moves.dispatch(backend,target,"triggered") and backend.applications==0 and not backend.complete_move_state_cast,
        "Animation refusal must not grant a silent buff")
    local asc,anim,montage,nativeEffect
    backend,asc,anim,montage,nativeEffect=fixture();nativeEffect.invalid=true
    check(not Moves.dispatch(backend,target,"triggered") and backend.plays==0,"Missing state resources must not start an empty gesture")
    backend,asc=fixture();asc.invalid=true
    check(not Moves.dispatch(backend,target,"triggered") and backend.plays==0,"Missing ASC must reject the cast")
    backend=fixture();Moves.dispatch(backend,target,"triggered",false,nil,"owner")
    Moves.abort(backend,target,"other")
    check(backend.complete_move_state_cast~=nil,"Another binding cannot abort this cast")
    Moves.abort(backend,target,"owner")
    check(not backend.complete_move_state_cast and backend.stops==1 and backend.applications==0,"Aborting the owner must clean unfinished preparation")
    for _,phase in ipairs({"completed","canceled"}) do
        check(Moves.dispatch(backend,target,phase) and backend.plays==1,"Release must not start another gesture")
    end
    for _,settings in ipairs({{},{super_armor=true},{invincible=true},{super_armor=true,invincible=true}}) do
        for _,ending in ipairs({"complete","reset","abort","replacement","ground"}) do
            backend=fixture();backend.tags[armor]=2;backend.tags[invincible]=3
            Moves.dispatch(backend,target,"triggered",false,settings,"protected-owner")
            local armorCount,invincibleCount=2+(settings.super_armor and 1 or 0),3+(settings.invincible and 1 or 0)
            check(backend.tags[armor]==armorCount and backend.tags[invincible]==invincibleCount,"Each flag must independently add one count while preserving existing buffs")
            Moves.dispatch(backend,target,"triggered",false,{super_armor=true,invincible=true},"other-owner")
            check(backend.tags[armor]==armorCount and backend.tags[invincible]==invincibleCount,"Another binding must not replace or extend the active cast's protection")
            backend.position=effect.applyTime;Moves.update(backend)
            check(backend.tags[armor]==armorCount and backend.tags[invincible]==invincibleCount,"Protection must span the startup/recovery boundary")
            if ending=="complete" then backend.position=0;Moves.update(backend)
            elseif ending=="reset" then Moves.reset(backend)
            elseif ending=="abort" then Moves.abort(backend,target,"protected-owner")
            elseif ending=="replacement" then backend.current=object();Moves.update(backend)
            else backend.tags["CharacterState.Space.Ground"]=nil;Moves.update(backend) end
            check(not backend.complete_move_state_cast and backend.tags[armor]==2 and backend.tags[invincible]==3
                and backend.tags[effect.qualificationTag]==1,"Recovery cleanup must remove only this cast's protection and retain the original state effect: " .. ending)
            Moves.reset(backend)
            check(backend.tags[armor]==2 and backend.tags[invincible]==3,"Repeated cleanup must not remove another source's tags")
        end
    end
    backend=fixture();backend.reject_animation=true
    check(not Moves.dispatch(backend,target,"triggered",false,{super_armor=true,invincible=true})
        and not backend.protection_writes,"Rejected animation must not install protection")
    backend=fixture();backend.tags[effect.qualificationTag]=1
    check(Moves.dispatch(backend,target,"triggered",false,{super_armor=true,invincible=true})
        and not backend.protection_writes,"An already active buff must not install idle protection")
    backend=fixture();backend.reject_protection=true
    check(not pcall(Moves.dispatch,backend,target,"triggered",false,{super_armor=true,invincible=true})
        and not backend.complete_move_state_cast and backend.stops==1
        and (backend.tags[armor] or 0)==0 and (backend.tags[invincible] or 0)==0,
        "Partial protection setup failure must clean its successful tag and gesture")
end
print("AzureDragonMoveTests PASS " .. checks)
