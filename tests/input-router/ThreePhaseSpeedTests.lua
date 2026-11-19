package.path = "prototype/input-router/ue4ss/Scripts/?.lua;" .. package.path
local Costs = require("resource-costs")
local windows = require("timeline-phases")
local checks, timelines, writes = 0, {}, 0
local function check(value, message) assert(value, message); checks = checks + 1 end
function FName(value) return {ToString=function() return value end} end
local function object(address, fields)
    local value = fields or {}
    function value:IsValid() return true end
    function value:GetAddress() return address end
    function value:GetPropertyValue(name) return self[name] end
    function value:IsA() return true end
    return value
end
local backend = {}
function backend:object() return object("class") end
function backend:invoke(value, path, argument)
    if path:find(":GetPlayTimelineTask",1,true) then return value.task end
    if path:find(":GetTimelineByName",1,true) then return timelines[argument:ToString()] end
    if path:find(":SetPlayRate",1,true) then value.rate=argument; writes=writes+1; return end
    error(path)
end
local costs = setmetatable({backend=backend}, Costs)
local function fixture(rows, name, baseline, settings)
    timelines = {}
    for _, row in ipairs(rows) do timelines[row.timeline] = object(row.timeline,{bAutoPlay=true}) end
    local task = object("task",{Timeline=timelines[name],CurrentTime=0,rate=baseline})
    local instance = object("instance",{task=task,["Action Phase"]={TagName=FName("CharacterState.Action.Phase.Start")}})
    local state = {instance=instance,startup=settings[1],attack=settings[2],recovery=settings[3],native_windows=rows,
        timeline_rates={[timelines[name]:GetAddress()]=baseline}}
    local function at(time, expected)
        task.CurrentTime=time
        costs:update_speed(state)
        check(math.abs(task.rate-expected*baseline)<1e-10, name.." at "..time..": "..tostring(task.rate))
    end
    return state,task,at
end
local count, instant = 0,0
for class, rows in pairs(windows) do
    for _, row in ipairs(rows) do
        count=count+1
        for _, rates in ipairs({{2,3,4},{1,.1,1},{1,1,10},{.1,10,.5}}) do
            local state,task,at = fixture(rows,row.timeline,.75,rates)
            if row.attack_start>0 then at(row.attack_start/2,rates[1]) end
            if row.attack_start<row.attack_end then
                at(row.attack_start,rates[2])
                at((row.attack_start+row.attack_end)/2,rates[2])
            else instant=instant+1 end
            at(row.attack_end,rates[3])
            at(row.attack_end+1,rates[3])
            local previous=writes
            at(row.attack_end+2,rates[3])
            check(writes==previous,"stable recovery must not rewrite its speed")
        end
    end
end
check(count==1974,"all inherited player attack timelines must be exercised")
check(instant==65*4,"instant launch timelines have no invented attack duration")

local yanyue="/PBZCombatAsset/ActorData/Players/Hun/Abilities/YanYueDao/GA_Hun_YanYueDao_C.GA_Hun_YanYueDao_C_C"
local state,task,at=fixture(assert(windows[yanyue]),"NormalEnd",1.25,{2,3,10})
at(.5,2)
at(1.5,3)
at(2.1995768547058105,10)
at(3,10)
check(state.instance["Action Phase"].TagName:ToString()=="CharacterState.Action.Phase.Start",
    "Yan Yue recovery must not depend on the native phase tag")

local selected={timeline="NormalEnd",entry_time=1.5,attack_start=1.8,attack_end=1.9}
state.phase_window=selected
state.task=nil
at(1.6,2)
at(1.85,3)
at(2,10)
costs:set_rate(task,state.base_rate)
check(task.rate==1.25,"completion restores the actual native baseline")
print("ThreePhaseSpeedTests PASS "..checks.." / "..count.." timelines")
