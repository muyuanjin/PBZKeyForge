package.path = "prototype/input-router/ue4ss/Scripts/?.lua;"..package.path
local checks,hooks,current = 0,{},nil
local function check(value,message) assert(value,message);checks=checks+1 end
local function param(value) return {get=function() return value end,set=function(_,v) value=v end} end
local function array(values) return setmetatable({GetArrayNum=function() return #values end},{__index=values}) end
function FName(value) return {ToString=function() return value end} end
local classes,nextClass = {},1000
local function object(address,properties)
    local value=properties or {}
    function value:IsValid() return self.valid~=false end
    function value:GetAddress() return address end
    function value:GetFullName() return "Object "..self.path end
    function value:GetClass() return StaticFindObject(self.path) end
    function value:GetPropertyValue(name) return self[name] end
    function value:SetPropertyValue(name,v) self[name]=v end
    function value:IsA() return false end
    return value
end
function StaticFindObject(path)
    if not classes[path] then nextClass=nextClass+1;classes[path]=object(nextClass,{path=path}) end
    return classes[path]
end
function RegisterHook(path,pre,post)
    if path:find("/PBZCombatAsset/",1,true) then
        check(post==nil,"Blueprint hooks use only their first callback, which UE4SS runs after the script body")
        hooks[path]={script_post=pre};return 1,1
    end
    hooks[path]={pre=pre,post=post};return 1,2
end
function UnregisterHook(path) hooks[path]=nil end
package.loaded["script-context"]={new=function() return {
    ability_damage=function() end,update_damage=function() end,reset=function() end,
    owner=function(_,states) return current and states[current:GetAddress()] end,
    interface_hook=function(_,_,path,pre,post) return RegisterHook(path,pre,post) end
} end}
local Costs=require("resource-costs")
local Router=require("router")
local class="/PBZCombatAsset/ActorData/Players/Hun/Abilities/XieShan/GA_Hun_XieShan_DB.GA_Hun_XieShan_DB_C"
local tag="Ability.Action.Hun.Heavy.XieShan.DB"
local selectPath=class..":SelectElementTimeline"
local weaponPath="/Script/SGameCombatSystem.CharacterWeaponsComponent:"
local randomCalls,randomIndex=0,1
math.random=function(limit)
    randomCalls=randomCalls+1
    check(randomIndex<=limit,"random choices respect the real third-slot upgrade")
    return randomIndex
end
local function fixture()
    hooks={}
    local tags={GameplayTags=array({{TagName=FName(tag)}})}
    local attack=object(1,{path=class,bIsActive=false,AbilityTags=tags})
    local cdo=object(2,{path=class,AbilityTags=tags})
    local spec={Ability=cdo,ActiveCount=0,NonReplicatedInstances=array({attack}),ReplicatedInstances=array({})}
    local pawn,component,weapon=object(3),object(4),object(5)
    local asc=object(6,{ActivatableAbilities={Items=array({spec})}})
    local backend={pawn=pawn,index=0,weapon=weapon,marks={0,0,0},third=false,soul=false,events={},calls={}}
    function backend:receiver() self.receiverCalls=(self.receiverCalls or 0)+1;return asc end
    function backend:object(path) return StaticFindObject(path) end
    function backend:report() end
    function backend:invoke(value,path,a,b,out)
        self.calls[path]=(self.calls[path] or 0)+1
        if path:find(":GetAvatarActorFromActorInfo",1,true) then return value.avatar or pawn end
        if path:find(":GetComponentByClass",1,true) then return component end
        if path==weaponPath.."GetCurrentWeaponIndex" then return self.index end
        if path==weaponPath.."GetSlotWeapon" then out.WeaponConfig=self.weapon;return true end
        error(path)
    end
    -- The cooked selector accepts exactly two marks, or three with the upgrade.
    -- ReadStoredElementTimeline evaluates it twice before consuming the marks.
    function backend:native(instance)
        instance=instance or attack
        local result,full
        for repeatIndex=1,2 do
            local f,i,t=table.unpack(self.marks)
            local total=f+i+t
            local combination=f>0 and (i>0 and (t>0 and "Lightning_Fire_Ice" or "Fire_Ice")
                or (t>0 and "Fire_Lightning" or "Fire_Fire"))
                or (i>0 and (t>0 and "Lightning_Ice" or "Ice_Ice") or "Lightning_Lightning")
            local valid=total==2 or total==3 and self.third
            local timeline=param(FName(valid and combination..(self.soul and "_Enhanced" or "_Normal") or "Fail"))
            local charge=param(total==3 and self.third and combination~="Lightning_Fire_Ice")
            if hooks[selectPath] then
                hooks[selectPath].script_post(param(instance),param(f),param(i),param(t),param(self.third),param(self.soul),timeline,charge)
            end
            if repeatIndex==1 then result,full=timeline:get():ToString(),charge:get()
            else check(result==timeline:get():ToString() and full==charge:get(),"both native selector evaluations use the same effect") end
        end
        self.events[#self.events+1]={timeline=result,full=full}
        if result~="Fail" then self.marks={0,0,0} end
        instance.bIsActive=true
        return true
    end
    function backend:finish()
        attack.bIsActive=false
        if self.resource_costs then self.resource_costs:update() end
    end
    function backend:dispatch(target,phase,_,_,bypass,settings)
        if phase=="completed" or phase=="canceled" then return true end
        current=attack
        local result=Costs.with(self,target,bypass,function()
            if self.refuse then return false end
            return self:native()
        end,settings)
        current=nil
        return result
    end
    local target={kind="ability",tag=tag}
    function backend:cast(settings,bypass,exact)
        self:finish()
        return self:dispatch(exact and {kind="move",ability_class=class} or target,"triggered",true,nil,bypass,settings)
    end
    return backend,attack
end

for _,exact in ipairs({false,true}) do
    local b=fixture()
    local binding={id="keyboard"}
    b:cast(binding,false,exact)
    check(b.events[#b.events].timeline=="Fail","default binding retains the zero-mark failure")
    check(not b.receiverCalls,"ordinary untuned bursts do not enumerate granted abilities for effect tracking")
    b.marks={1,0,0};b:cast(binding,false,exact)
    check(b.events[#b.events].timeline=="Fail","default binding retains the one-mark failure")
    local before=randomCalls
    randomIndex=5;b:cast(binding,true,exact)
    check(b.events[#b.events].timeline=="Fire_Lightning_Normal" and randomCalls==before+1,"resource bypass chooses one valid random effect")
    randomIndex=2;b:cast(binding,true,exact)
    check(b.events[#b.events].timeline=="Fire_Lightning_Normal" and randomCalls==before+1,"empty repeated casts reuse the recorded effect")
    b.marks={0,2,0};b:cast(binding,true,exact)
    check(b.events[#b.events].timeline=="Ice_Ice_Normal","real marks select their native effect and replace the record")
    b:cast(binding,true,exact)
    check(b.events[#b.events].timeline=="Ice_Ice_Normal","the latest real-mark release is remembered")
    b:cast(binding,false,exact)
    check(b.events[#b.events].timeline=="Fail","disabling bypass restores failure even with a cached effect")
    b.third,b.soul=true,true;b.marks={2,1,0};b:cast(binding,false,exact)
    check(b.events[#b.events].timeline=="Fire_Ice_Enhanced" and b.events[#b.events].full,"ordinary successful binding records the native full-charge effect")
    b:cast(binding,true,exact)
    check(b.events[#b.events].timeline=="Fire_Ice_Enhanced" and b.events[#b.events].full,"fallback retains both the previous effect and its full-charge flag")
    b.marks={2,0,0};b:native()
    randomIndex=13;b:cast(binding,true,exact)
    check(b.events[#b.events].timeline=="Lightning_Fire_Ice_Enhanced" and not b.events[#b.events].full,"an original-input burst clears the binding record and can choose unlocked chaos")
    b.index=1;b.resource_costs:update();b.index=0;b.resource_costs:update()
    randomIndex=8;b:cast(binding,true,exact)
    check(b.events[#b.events].timeline=="Fire_Fire_Enhanced" and not b.events[#b.events].full,"switching away and back advances from chaos")
    b.weapon=object(20);randomIndex=1;b:cast(binding,true,exact)
    check(b.events[#b.events].timeline=="Ice_Ice_Enhanced","replacing the current weapon config advances the effect")
    hooks[weaponPath.."SetCurrentWeapon"].post()
    randomIndex=5;b:cast(binding,true,exact)
    check(b.events[#b.events].timeline=="Ice_Ice_Enhanced","reselecting the same weapon retains the record")
    b.index=1;hooks[weaponPath.."SetCurrentWeapon"].post()
    b.index=0;hooks[weaponPath.."SetCurrentWeapon"].post()
    b:cast(binding,true,exact)
    check(b.events[#b.events].timeline=="Lightning_Lightning_Enhanced","reflected weapon changes advance the effect")
    b:cast({id="controller"},true,exact)
    randomIndex=3;b:cast(binding,true,exact)
    check(b.events[#b.events].timeline=="Lightning_Lightning_Enhanced","another binding's burst clears the previous binding record")
    local previous=b.events[#b.events].timeline
    b.refuse=true;randomIndex=6;check(not b:cast(binding,true,exact),"native activation refusal is preserved")
    b.refuse=false;b:cast(binding,true,exact)
    check(b.events[#b.events].timeline==previous,"activation refusal does not replace the remembered effect")
    b.resource_costs:reset()
    check(not next(hooks),"reset removes the mark selector and weapon observations")
    b.resource_costs=nil;randomIndex=6;b:cast(binding,true,exact)
    check(b.events[#b.events].timeline=="Lightning_Ice_Enhanced","reset discards remembered effects")
    b.resource_costs:reset()
end

do
    local b=fixture()
    randomIndex=4;b:cast({id="player"},true)
    local before=randomCalls
    local enemy=object(77,{path=class,avatar=object(78)})
    b.marks={2,0,0};b:native(enemy);b.marks={0,0,0}
    randomIndex=1;b:cast({id="player"},true)
    check(b.events[#b.events].timeline=="Fire_Ice_Normal" and randomCalls==before,"another actor cannot clear or replace the player's record")
    b:finish()
    local initial={}
    for path,count in pairs(b.calls) do initial[path]=count end
    for frame=1,2000 do b.resource_costs:update() end
    for path,count in pairs(b.calls) do
        check(count-(initial[path] or 0)==(path==weaponPath.."GetCurrentWeaponIndex" and 2000 or 0),
            "stable frames query only the cached component's current index: "..path)
    end
    check(randomCalls==before,"stable frames never reroll the recorded effect")
    b.index=1;b.resource_costs:update();initial=b.calls[weaponPath.."GetCurrentWeaponIndex"]
    for frame=1,2000 do b.resource_costs:update() end
    check(b.calls[weaponPath.."GetCurrentWeaponIndex"]==initial,"weapon polling stops as soon as the record is cleared")
    b.resource_costs:reset()
end

for _,category in ipairs({"equipment","unlock","stance","movement","combo","context"}) do
    local b=fixture()
    randomIndex=4;b:cast({id="relaxed",restriction_bypasses={category}},false)
    check(b.events[#b.events].timeline=="Fire_Ice_Normal","restriction bypass also handles empty marks: "..category)
    b.resource_costs:reset()
end

for index=1,13 do
    local b=fixture()
    b.third,b.soul=true,index%2==0
    randomIndex=index;b:cast({id="random"},true)
    check(b.events[#b.events].timeline~="Fail","every random outcome is a real burst")
    check(b.events[#b.events].full==(index>6 and index<13),"random outcomes preserve native full-charge distinctions")
    b.resource_costs:reset()
end

for _,third in ipairs({false,true}) do
    local b=fixture()
    b.third=third
    randomIndex=1
    local expected={"Fire_Fire", "Ice_Ice", "Lightning_Lightning", "Fire_Ice", "Fire_Lightning", "Lightning_Ice"}
    if third then expected[#expected+1]="Lightning_Fire_Ice" end
    for round=1,#expected+1 do
        b:cast({id="cycle"},true)
        local timeline=expected[(round-1)%#expected+1].."_Normal"
        check(b.events[#b.events].timeline==timeline,"weapon switch cycles through available combinations")
        b:cast({id="cycle"},true)
        check(b.events[#b.events].timeline==timeline,"repeated use keeps the current effect")
        b.index=1;b.resource_costs:update();b.index=0;b.resource_costs:update()
    end
    b.resource_costs:reset()
end

for _,case in ipairs({
    {"Fire_Fire",{2,0,0}}, {"Ice_Ice",{0,2,0}}, {"Lightning_Lightning",{0,0,2}},
    {"Fire_Ice",{1,1,0}}, {"Fire_Lightning",{1,0,1}}, {"Lightning_Ice",{0,1,1}},
    {"Lightning_Fire_Ice",{1,1,1}}
}) do
    local b,attack=fixture()
    local target={kind="move",ability_class=class,xieshan_combination=case[1]}
    b.third=true
    b.marks=case[2]
    b:dispatch(target,"triggered",true,nil,false,{id=case[1]})
    check(b.events[#b.events].timeline==case[1].."_Normal","matching marks select "..case[1])
    b:finish()
    b.marks={0,2,0}
    if case[1]=="Ice_Ice" then b.marks={2,0,0} end
    b:dispatch(target,"triggered",true,nil,false,{id=case[1]})
    check(b.events[#b.events].timeline=="Fail" and b.marks[1]+b.marks[2]+b.marks[3]==2,
        "mismatched marks are retained for "..case[1])
    b:finish()
    b.marks={0,0,0};b.soul=true
    b:dispatch(target,"triggered",true,nil,true,{id=case[1]})
    check(b.events[#b.events].timeline==case[1].."_Enhanced","bypass selects the bound forged effect")
    b:native(attack)
    check(b.events[#b.events].timeline==case[1].."_Enhanced","delayed selection retains the bound effect")
    b.resource_costs:reset()
end

do
    local b=fixture()
    local target={kind="move",ability_class=class,xieshan_combination="Fire_Ice"}
    b.marks={1,1,1}
    b:dispatch(target,"triggered",true,nil,false,{id="fan"})
    check(b.events[#b.events].timeline=="Fail", "the third slot must be unlocked")
    b:finish()
    b.third=true;b.marks={2,1,0}
    b:dispatch(target,"triggered",true,nil,false,{id="fan"})
    check(b.events[#b.events].timeline=="Fire_Ice_Normal" and b.events[#b.events].full,
        "matching three marks retain native full charge")
    b:finish()
    b.marks={1,0,0}
    b:dispatch(target,"triggered",true,nil,false,{id="fan",restriction_bypasses={"stance"}})
    check(b.events[#b.events].timeline=="Fire_Ice_Normal", "restriction bypass selects the bound effect")
    b.resource_costs:reset()
end

for _,key in ipairs({"G","Gamepad_FaceButton_Right"}) do
    local b=fixture()
    randomIndex=2
    local router=Router.new({targets={burst={kind="ability",tag=tag}},bindings={
        {id=key,keys={key},trigger="press",default_trigger=true,bypass_resources=true,outputs={"burst"}}
    }},b)
    router:step(0,{[key]=true});b:finish()
    local before=randomCalls
    router:step(.1,{[key]=true});b:finish()
    router:step(.2,{[key]=false})
    check(#b.events==2 and randomCalls==before,"held keyboard/controller bindings repeat the same remembered effect")
    b.resource_costs:reset()
end
print("XieShanBurstTests PASS "..checks)
