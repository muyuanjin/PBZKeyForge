package.path = "prototype/input-router/ue4ss/Scripts/?.lua;" .. package.path
local Costs,Recovery = require("resource-costs"),require("recovery")
local windows = require("timeline-phases")
local checks,ended,blends,restored = 0,0,{},0
local function check(value,message) assert(value,message); checks=checks+1 end
function FName(value) return {ToString=function() return value end} end
local function object(id,fields)
    local value = fields or {}
    function value:IsValid() return not self.invalid end
    function value:GetAddress() return id end
    function value:GetPropertyValue(name) return self[name] end
    function value:IsA() return true end
    function value:GetFullName() return "AnimMontage "..self.path..".Montage" end
    return value
end
local timeline,task,instance,selected = object(1),object(2),object(3),nil
task.Timeline,instance.task,instance.bIsActive = timeline,task,true
local mesh,anim,montage = object(4),object(5),object(6)
local onBlend
local backend = {pawn=object(7,{Mesh=mesh})}
function backend:object() return object(8) end
function backend:invoke(value,path,first,second)
    if path:find(":GetPlayTimelineTask",1,true) then return value.task end
    if path:find(":GetTimelineByName",1,true) then return first:ToString()==selected.timeline and timeline or nil end
    if path:find(":GetAnimInstance",1,true) then return anim end
    if path:find(":GetCurrentActiveMontage",1,true) then return montage end
    if path:find(":Montage_Stop",1,true) then
        check(value==anim and second==montage,"blend only this action's montage")
        if onBlend then onBlend() end
        blends[#blends+1]=first; return
    end
    if path:find(":Move Cancel Ability",1,true) then
        check(value==instance,"complete only the tuned active instance")
        instance.bIsActive=false; ended=ended+1; return
    end
    error(path)
end
local costs = setmetatable({backend=backend,instances={}},Costs)
function costs:restore(id) check(id==3,"restore the completed instance's parameters"); self.instances[id]=nil; restored=restored+1 end
local function arm(row,mode)
    selected=row; task.CurrentTime=0; instance.bIsActive=true
    local state = {instance=instance,native_windows={row},recovery_mode=mode,recovery_delay=.15,recovery_blend=.2}
    costs.instances[3]=state
    montage.path=row.montages[1] or "/Fixture.OtherMontage"
    return state
end
local count,shortened,phases=0,0,0
for _,rows in pairs(windows) do
    for _,row in ipairs(rows) do
        count=count+1
        check(row.recovery_safe>=row.attack_end,"required events cannot finish before the last retained attack")
        check(row.duration+.0002>=row.recovery_safe,"recovery boundary retains the authored event trigger offsets")
        local state=arm(row,"input")
        task.CurrentTime=row.attack_end
        check(not Recovery.ready(costs,state),"last projectile alone cannot grant cancellation")
        task.CurrentTime=row.recovery_safe+.15
        check(not Recovery.ready(costs,state),"wait for events at the boundary and the selected retained recovery")
        if row.recovery_safe+.15<row.duration then
            shortened=shortened+1
            task.CurrentTime=row.recovery_safe+.151
            check(Recovery.ready(costs,state)==row,"eligible recovery uses its own timeline")
            local before=ended
            costs:recover(false)
            check(ended==before and instance.bIsActive,"input mode preserves natural playback without input")
            costs:recover(true)
            check(ended==before+1 and not costs.instances[3],"movement or follow-up input ends recovery and releases ownership")
        end
        for _,phase in ipairs(row.phases or {}) do
            phases=phases+1
            local state=arm(row,"input")
            state.phase_window={timeline=row.timeline,entry_time=phase.entry_time,attack_end=phase.attack_end}
            task.CurrentTime=phase.recovery_safe+.15
            check(not Recovery.ready(costs,state),"an independent phase retains its own required events and delay")
            task.CurrentTime=phase.recovery_safe+.151
            check(Recovery.ready(costs,state)==row,"independent phase boundaries supersede the complete ability envelope")
        end
    end
end
check(count==1974 and shortened>0,"scan every extracted attack timeline")
check(phases>=46,"include every configured independent phase window")
local yanyue="/PBZCombatAsset/ActorData/Players/Hun/Abilities/YanYueDao/GA_Hun_YanYueDao_C.GA_Hun_YanYueDao_C_C"
local row
for _,value in ipairs(windows[yanyue]) do if value.timeline=="NormalEnd" then row=value end end
check(row and row.recovery_safe>2.4226 and row.recovery_safe<2.4228,
    "Yan Yue retains the 2.1996-second buff and the 2.4227-second effect cleanup")
for _,mode in ipairs({"native","input","auto"}) do
    local state=arm(row,mode); local before=ended
    for _,time in ipairs({2.05085,2.19958,2.42267,2.57}) do
        task.CurrentTime=time; costs:recover(true)
        check(ended==before,"buff, effect duration and retained recovery must precede completion")
    end
    task.CurrentTime=2.58; costs:recover(false)
    check((ended==before+1)==(mode=="auto"),"automatic completion requires no input; native/input do")
    if mode=="input" then
        costs:recover(true); check(ended==before+1 and blends[#blends]==.2,"input cancellation applies the independent blend time")
    end
end
local state=arm(row,"auto"); montage.path="/Fixture.OtherMontage"; task.CurrentTime=3
local before=#blends; costs:recover(false)
check(#blends==before,"another montage must not be blended out")
state=arm(row,"auto"); instance.bIsActive=false
check(not Recovery.ready(costs,state),"ended abilities are never completed again")
check(ended==restored,"each normal completion releases its policy exactly once")
state=arm(row,"input"); state.recovery_delay=0; task.CurrentTime=row.recovery_safe
check(not Recovery.ready(costs,state),"zero retained recovery still waits for the final event trigger")
task.CurrentTime=row.recovery_safe+.00001
check(Recovery.ready(costs,state)==row,"zero retained recovery allows completion after all event triggers")
state=arm(row,"auto"); task.CurrentTime=3; before=ended
onBlend=function() instance.task=object(9,{Timeline=timeline}) end
costs:recover(false)
check(ended==before and costs.instances[3]==state,"montage callbacks that start a new task must preserve that action")
instance.task=task; onBlend=nil
state=arm(row,"auto"); task.CurrentTime=3
local replacement={instance=instance,recovery_mode="native"}
onBlend=function() instance.bIsActive=false; costs.instances[3]=replacement end
before=restored; costs:recover(false)
check(restored==before and costs.instances[3]==replacement,"montage callbacks cannot restore another activation's ownership")
onBlend=nil
print("NaturalRecoveryTests PASS "..checks.." / "..count.." timelines / "..shortened.." shorter recoveries")
