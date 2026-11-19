local Router = dofile("prototype/input-router/ue4ss/Scripts/router.lua")
local count = 0
local function check(ok, message)
    assert(ok, message)
    count=count+1
end
local function rig(bindings, targets)
    local backend={ events={} }
    function backend:allowed(when, context) return context and context[when] == true end
    function backend:dispatch(target, phase, value, id, bypassResources, settings)
        self.events[#self.events+1]={target=target.path or target.tag,phase=phase,value=value,id=id,bypass_resources=bypassResources,settings=settings}
    end
    targets=targets or { a={kind="action",path="a",value_type="bool"} }
    local router=Router.new({targets=targets,bindings=bindings},backend)
    local function step(t, snapshot, context)
        backend.events={}
        router:step(t,snapshot,context)
        return backend.events
    end
    return router,backend,step
end

do
    local bindings={}
    for index=1,64 do
        bindings[index]={id="stable"..index,keys={"K"..index},consume=true,outputs={"a"}}
    end
    local checks=0
    local backend={events={}}
    function backend:target_failures() return {} end
    function backend:target_failed() checks=checks+1;return false end
    function backend:dispatch() return true end
    local router=Router.new({targets={a={kind="action",path="a"}},bindings=bindings},backend)
    for frame=1,120 do router:step(frame/60,{}, {}) end
    check(checks==0,"stable consumers without reservations or failures rescanned target availability")
end

do
    local bindings={}
    for index=1,64 do
        bindings[index]={id="alloc"..index,keys={"K"..index},consume=index%3==0,outputs={"a"}}
    end
    local backend={events={}}
    function backend:target_failures() return {} end
    function backend:target_failed() return false end
    function backend:dispatch() return true end
    local router=Router.new({targets={a={kind="action",path="a"}},bindings=bindings},backend)
    for frame=1,100 do router:step(frame/60,{}, {}) end
    collectgarbage("collect");collectgarbage("stop")
    local before=collectgarbage("count")
    for frame=1,2000 do router:step(frame/60,{}, {}) end
    local allocated=collectgarbage("count")-before
    collectgarbage("restart")
    check(allocated<8192,"stable routing allocated per-rule closures: "..allocated.." KiB")
end

do
    local target={kind="lua"}
    local backend={}
    function backend:target_failures() return {} end
    function backend:target_failed() return false end
    function backend:dispatch() return true end
    local router=Router.new({targets={target=target},bindings={{id="x",keys={"X"},outputs={"target"}}}},backend)
    router:step(0,{X=1},{})
    router:detach()
    check(next(router.config.targets)==nil and #router.rules==0 and #router:keys()==0 and next(router.previous)==nil,
        "detaching a player session retained targets, rules or active outputs")
end

do
    local calls={}
    local backend={generation=1}
    function backend:target_failures() return {} end
    function backend:target_failed() return false end
    function backend:dispatch(target)
        calls[#calls+1]=target.path
        self.generation=2
        return true,false
    end
    local router=Router.new({targets={first={kind="lua",path="first"},second={kind="lua",path="second"}},bindings={
        {id="first",keys={"G"},trigger="pulse",interval=.1,outputs={"first"}},
        {id="second",keys={"G"},trigger="pulse",interval=.1,outputs={"second"}}
    }},backend)
    router:step(0,{G=1},{generation=1})
    check(#calls==1 and calls[1]=="first" and #router.rules==0 and next(router.config.targets)==nil,
        "mid-step generation change continued with outputs or targets from the previous player")
end

do
    local calls={}
    local backend={generation=1}
    local router
    function backend:target_failures() return {} end
    function backend:target_failed() return false end
    function backend:dispatch(target)
        calls[#calls+1]=target.path
        self.generation=2
        router:detach()
        return true,false
    end
    router=Router.new({targets={first={kind="lua",path="first"},second={kind="lua",path="second"}},bindings={
        {id="direct-outputs",keys={"G"},trigger="pulse",interval=.1,outputs={"first","second"}}
    }},backend)
    check(router:step(0,{G=1},{generation=1})==false and #calls==1 and calls[1]=="first"
        and next(router.config.targets)==nil,
        "synchronous invalidation during direct dispatch continued to the next output")
end

do
    local bindings={}
    for i=1,128 do bindings[i]={id="b"..i,keys={"K"..i},outputs={"a"}} end
    local router,backend,step=rig(bindings)
    check(#router:keys()==128,"128 bindings must not use save slots")
    check(step(0,{K1=1})[1].phase=="started","first source begins action")
    check(step(0.1,{K128=1})[1].phase=="triggered","changing sources must not release held action")
    check(step(0.2,{})[1].phase=="completed","last source release completes action")
    check(#step(0.3,{})==0,"completion must not repeat")
end

do
    local router,backend,step=rig({
        {id="combo",keys={"LB","A"},trigger="press",consume={"A"},outputs={"dash"}},
        {id="guard",keys={"LB"},outputs={"a"}},
        {id="jump",keys={"A"},trigger="press",outputs={"jump"}}
    },{a={kind="action",path="guard",value_type="bool"},
        dash={kind="ability",tag="dash"},jump={kind="action",path="jump",value_type="bool"}})
    local e=step(0,{LB=1,A=1})
    check(#e==2,"chord must consume jump and preserve guard")
    check(e[1].target=="dash","chord dispatches intended ability")
    e=step(0.1,{LB=1,A=1})
    check(#e==1 and e[1].target=="guard","held chord must not retrigger ability or jump")
    e=step(0.2,{A=1})
    check(#e==1 and e[1].phase=="completed","releasing chord modifier must not produce a delayed jump")
end

do
    local router,backend,step=rig({{id="hold",keys={"K"},trigger="hold",seconds=0.3,outputs={"a"}}})
    check(#step(0,{K=1})==0,"hold must wait")
    check(#step(0.29,{K=1})==0,"hold threshold")
    check(step(0.3,{K=1})[1].phase=="started","hold begins at threshold")
    check(step(0.4,{})[1].phase=="completed","hold release")
end

do
    local _,_,step=rig({{id="tap",keys={"K"},trigger="tap",seconds=0.25,outputs={"a"}}})
    step(0,{K=1})
    check(step(0.1,{})[1].phase=="started","short tap")
    check(step(0.2,{})[1].phase=="completed","tap action must release next frame")
    step(0.3,{K=1})
    check(#step(0.6,{})==0,"long hold must not count as tap")
end

do
    local _,_,step=rig({{id="double",keys={"K"},trigger="multi_tap",count=2,interval=0.3,outputs={"a"}}})
    check(#step(0,{K=1})==0,"first tap waits")
    step(0.05,{})
    check(step(0.1,{K=1})[1].phase=="started","second tap fires")
    step(0.15,{})
    check(#step(1,{K=1})==0,"expired tap count must reset")
end

do
    local _,_,step=rig({{id="sequence",trigger="sequence",steps={"A","B","A"},interval=0.3,outputs={"a"}}})
    step(0,{A=1}); step(0.1,{B=1})
    check(step(0.2,{A=1})[1].phase=="started","ordered sequence fires")
    step(0.3,{}); step(0.4,{A=1}); step(1,{B=1})
    check(#step(1.1,{A=1})==0,"sequence timeout must discard partial progress")
end

do
    local router,backend,step=rig({{id="axis",axis="LeftX",keys={"Shift"},trigger="axis",threshold=0.1,
        outputs={{target="a",value={x=0,y=1}}}}},{a={kind="action",path="move",clamp=1}})
    check(#step(0,{LeftX=-0.8})==0,"axis chord requires modifier")
    local e=step(0.1,{LeftX=-0.8,Shift=1})
    check(e[1].value.y==-0.8,"signed analog magnitude and vector swizzle")
    check(step(0.2,{LeftX=0.01,Shift=1})[1].phase=="completed","axis deadzone releases")
end

do
    local router,backend,step=rig({{id="guarded",keys={"K"},when="playing",outputs={"a"}}},
        {a={kind="action",path="movement",resume_continuous=true}})
    check(#step(0,{K=1},{playing=false})==0,"guard rejects input")
    check(step(0.1,{K=1},{playing=true})[1].phase=="started","guard can enable held action")
    check(step(0.2,{K=1},{playing=false})[1].phase=="canceled","guard transition must cancel without firing release-trigger actions")
    step(0.3,{K=1},{playing=true})
    backend.events={}; router:reset()
    check(#backend.events==1 and backend.events[1].phase=="completed","reload or focus loss releases live output")
    check(#step(0.4,{}, {playing=true})==0,"reset leaves no stale output")
end

do
    local _,_,step=rig({{id="toggle",keys={"K"},trigger="toggle",outputs={"a"}}})
    check(step(0,{K=1})[1].phase=="started","toggle on")
    check(step(0.1,{})[1].phase=="triggered","toggle survives release")
    check(step(0.2,{K=1})[1].phase=="completed","toggle off")
end

do
    local _,_,step=rig({{id="pulse",keys={"K"},trigger="pulse",interval=0.2,outputs={"a"}}})
    check(step(0,{K=1})[1].phase=="started","pulse immediate")
    check(step(0.1,{K=1})[1].phase=="completed","pulse has a falling edge")
    check(step(0.2,{K=1})[1].phase=="started","pulse repeats")
end

do
    local _,_,step=rig({{id="multi",keys={"K"},trigger="press",outputs={"a","event","call"}}},
        {a={kind="action",path="a"},event={kind="event",tag="event"},call={kind="function",path="call"}})
    check(#step(0,{K=1})==3,"one key can trigger several target types")
    local e=step(0.1,{K=1})
    check(#e==1 and e[1].phase=="completed","function and event calls must not repeat while held")
end

do
    local ok=pcall(Router.new,{targets={},bindings={{id="bad",keys={"K"},outputs={"unknown"}}}},{})
    check(not ok,"unknown output must fail configuration loading")
    local _,_,step=rig({{id="custom",watch={"K"},evaluate=function(now,snapshot,context,st)
        return {active=snapshot.K==1 and context.ready,pulse=true,value=1}
    end,outputs={"a"}}})
    check(step(0,{K=1},{ready=true})[1].phase=="started","custom stateful trigger extension")
end

do
    local config = dofile("prototype/input-router/examples/demo.lua")
    local _,_,step = rig(config.bindings, config.targets)
    local events = step(0, {F10=1})
    check(#events == 2, "Default guard key must start deflect and stance together")
    events = step(0.1, {F10=1})
    check(#events == 2, "Held guard must sustain stance and release the deflect pulse")
    check(step(0.2, {})[1].phase == "completed", "Guard release must end the stance output")
end

do
    local _,_,step = rig({{id="vector", keys={"Stick"}, watch={"X","Y"},
        outputs={"a"}, evaluate=function(now, snapshot)
            return {active=true, value={x=snapshot.X,y=snapshot.Y,z=0}}
        end}}, {a={kind="action",path="move"}})
    local events = step(0,{X=0.6,Y=-0.8})
    check(#events==1 and events[1].value.x==0.6 and events[1].value.y==-0.8,
        "One vector sample must reach one modifier/trigger instance")
end

do
    local _,_,step = rig({
        {id="first",keys={"A"},outputs={"a"}},
        {id="second",keys={"B"},outputs={"alias"}}
    }, {a={kind="action",path="same"},alias={kind="action",path="same"}})
    local e=step(0,{A=1,B=1})
    check(#e==1 and e[1].value.x==2,"Aliases of one native action must aggregate")
    e=step(0.1,{B=1})
    check(#e==1 and e[1].phase=="triggered","Releasing one alias must not release another")
    e=step(0.2,{})
    check(#e==1 and e[1].phase=="completed","Native action must complete once")
end

do
    local router,backend,step=rig({{id="a",keys={"A"},outputs={"a"}}})
    step(0,{A=1})
    local dispatch=backend.dispatch
    function backend:dispatch(target,phase,value,id)
        if self.failRelease and phase=="completed" then return false end
        return dispatch(self,target,phase,value,id)
    end
    backend.failRelease=true
    check(not pcall(function() router:reset() end),"Failed release must fail reset")
    check(next(router.previous)~=nil,"Failed reset must retain pending release")
    backend.failRelease=false
    backend.events={}
    router:reset()
    check(#backend.events==1 and backend.events[1].phase=="completed" and next(router.previous)==nil,
        "Retry must release the retained native action")
end

do
    local _,backend,step=rig({
        {id="first",keys={"A"},outputs={"a"}},
        {id="second",keys={"B"},outputs={"b"}}
    },{a={kind="action",path="same",pipeline="first"},b={kind="action",path="same",pipeline="second"}})
    function backend:pipeline_identity(target) return target.pipeline end
    check(#step(0,{A=1,B=1})==2,"Distinct native modifier pipelines must be preserved")
    local e=step(.1,{B=1})
    check(#e==2 and e[1].phase=="triggered" and e[2].phase=="completed","The retired pipeline must receive zero while its sibling remains active")
    e=step(.2,{})
    check(#e==1 and e[1].phase=="completed","Final native completion must not duplicate pipelines")
end

do
    local config=dofile("prototype/input-router/ue4ss/Scripts/router-config.lua")
    check(config.enabled==false and #config.bindings==0 and next(config.targets)==nil,
        "Installed default must contain no demo rules")
end

do
    local _,backend,step=rig({
        {id="chord",keys={"LB","A"},trigger="press",consume={"A"},priority=10,outputs={"chord"}},
        {id="custom-single",keys={"A"},trigger="down",outputs={"a"}}
    },{chord={kind="ability",tag="chord"},a={kind="action",path="jump"}})
    check(#step(0,{LB=1,A=1}) == 1, "consuming chord must block an added custom single-key relation")
    check(#step(.1,{A=1}) == 0, "a custom single-key relation fired late after the chord modifier was released")
    step(.2,{})
    local events=step(.3,{A=1})
    check(#events == 1 and events[1].target == "jump", "fresh custom single-key input remained consumed after physical release")
end

for _,kind in ipairs({"release","tap"}) do
    local _,_,step=rig({
        {id="chord",keys={"LB","A"},trigger="press",consume={"A"},priority=10,outputs={"chord"}},
        {id="single",keys={"A"},trigger=kind,seconds=.5,outputs={"a"}}
    },{chord={kind="ability",tag="chord"},a={kind="action",path="single"}})
    step(0,{LB=1,A=1});step(.1,{A=1})
    check(#step(.2,{}) == 0, "physical release of a consumed key replayed its " .. kind .. " relation")
    step(.3,{A=1})
    check(#step(.4,{}) == 1, "a fresh " .. kind .. " relation could not rearm after consume")
end

do
    local _,backend,step=rig({
        {id="override-axis",axis="RightX",trigger="axis",consume=true,priority=10,outputs={"a"}},
        {id="original-axis",axis="RightX",trigger="axis",outputs={"other"}}
    },{a={kind="action",path="new"},other={kind="action",path="old"}})
    function backend:reserve_inputs(keys) self.reserved=keys end
    local events=step(0,{RightX=.8})
    check(#events==1 and events[1].target=="new","Axis consumption must block a lower priority axis binding")
    check(backend.reserved.RightX==true,"Axis consumption must reserve the native axis key")
end

do
    local backend={events={}}
    function backend:key_dimension() return 2 end
    function backend:dispatch(_,phase,value) self.events[#self.events+1]={phase=phase,value=value} end
    local config={targets={move={kind="action",path="move"}},bindings={
        {id="stick",axis="Gamepad_Left2D",trigger="axis",outputs={"move"}}}}
    local router=Router.new(config,backend)
    check(#router:keys()==3,"Vector axes must sample every signed component")
    router:step(0,{Gamepad_Left2D=.8,["Gamepad_Left2D@1"]=-.6,["Gamepad_Left2D@2"]=.8},{})
    check(backend.events[1].value.x==-.6 and backend.events[1].value.y==.8,
        "A 2D axis must retain its direction and signed components")
    config.bindings[1].outputs={{target="move",value={x=0,y=-1}}}
    router=Router.new(config,backend); backend.events={}
    router:step(0,{Gamepad_Left2D=.8,["Gamepad_Left2D@1"]=-.6,["Gamepad_Left2D@2"]=.8},{})
    check(backend.events[1].value.x==0 and backend.events[1].value.y==-.8,
        "An explicit vector must apply its direction to the axis magnitude")
end

do
    local _,backend,step=rig({
        {id="sequence",keys={},trigger="sequence",steps={{"LeftControl","J"},{"O"}},consume=true,priority=10,outputs={"a"}},
        {id="single",keys={"J"},outputs={"b"}}
    },{a={kind="action",path="a"},b={kind="action",path="b"}})
    function backend:reserve_inputs(keys) self.reserved=keys end
    local events=step(0,{LeftControl=1,J=1})
    check(#events==0 and backend.reserved.LeftControl and backend.reserved.J and backend.reserved.O,
        "A consuming sequence must reserve every step's keys and block the single-key action")
    step(.1,{})
    events=step(.2,{O=1})
    check(#events==1 and events[1].target=="a", "Consuming sequence did not complete after reserving its steps")
end

do
    local _,backend,step=rig({
        {id="higher",keys={"J"},consume=true,priority=20,outputs={"a"}},
        {id="sequence",keys={},trigger="sequence",steps={"J","O"},consume=true,outputs={"b"}}
    },{a={kind="action",path="a"},b={kind="action",path="b"}})
    function backend:reserve_inputs(keys) self.reserved=keys end
    step(0,{J=1})
    check(backend.reserved.J and not backend.reserved.O, "A sequence bypassed a higher priority rule that consumed its step")
    step(.1,{})
    local events=step(.2,{O=1})
    check(#events==0, "A blocked sequence retained progress from a consumed step")
end

do
    local _,backend,step=rig({
        {id="positive",keys={"A"},outputs={{target="a",value=1}}},
        {id="negative",keys={"B"},outputs={{target="a",value=-1}}},
        {id="sibling",keys={"C"},outputs={"b"}}
    },{a={kind="action",path="same",pipeline="first"},b={kind="action",path="same",pipeline="second"}})
    function backend:pipeline_identity(target) return target.pipeline end
    check(#step(0,{A=1,C=1}) == 2, "both independent pipelines must start")
    local events=step(.1,{A=1,B=1,C=1})
    check(#events == 2 and events[2].phase == "completed", "a pipeline whose contributions cancel must receive zero while its sibling continues")
    check(#step(.2,{A=1,B=1,C=1}) == 1, "canceled vector sum must not leave an active pipeline or repeat completion")
end

do
    local target={kind="action",path="hold",pipeline="first"}
    local router,backend,step=rig({{id="held",keys={"E"},trigger="hold",seconds=.5,outputs={"a"}}},{a=target})
    step(0,{E=1});step(.4,{E=1})
    local state=router.rules[1].state
    router=router:reconfigure({targets={a=target,extra={kind="action",path="extra"}},bindings={
        {id="held",keys={"E"},trigger="hold",seconds=.5,outputs={"a"}},
        {id="new",keys={"F"},trigger="press",outputs={"extra"}}
    }},{E=1},{})
    check(router.rules[1].state == state, "adding an unrelated rule must preserve a running hold timer")
    backend.events={};router:step(.6,{E=1},{})
    check(#backend.events == 1 and backend.events[1].phase == "started", "unrelated reconfiguration interrupted the held input threshold")
    backend.events={};router=router:reconfigure({targets={},bindings={}},{E=1},{})
    check(#backend.events == 1 and backend.events[1].phase == "canceled" and next(router.previous) == nil, "retired pipeline did not cancel exactly once during reconfiguration")
end

do
    local _,_,step=rig({{id="conditional",keys={"E"},when="allowed",outputs={"a","move"}}},
        {a={kind="action",path="execute"},move={kind="action",path="move",resume_continuous=true}})
    check(#step(0,{E=1},{allowed=true}) == 2, "conditional input must start both eligible outputs")
    local events=step(.1,{E=1},{allowed=false})
    check(#events == 2 and events[1].phase == "canceled" and events[2].phase == "canceled", "condition cancellation sent physical release")
    events=step(.2,{E=1},{allowed=true})
    check(#events == 1 and events[1].target == "move", "condition recovery replayed a held one-shot action")
    step(.3,{}, {allowed=true})
    check(#step(.4,{E=1},{allowed=true}) == 2, "conditional one-shot input did not rearm after physical release")
end

do
    local evaluations = 0
    local _,_,step=rig({
        {id="higher", keys={"LB","A"}, trigger="press", consume={"A"}, priority=10, outputs={"higher"}},
        {id="script", watch={"A"}, evaluate=function(_, snapshot)
            evaluations = evaluations + 1
            local active = (snapshot.A or 0) > 0
            return {active=active, pulse=active, value=1}
        end, outputs={"lower"}},
        {id="unrelated", watch={"B"}, evaluate=function(_, snapshot)
            local active = (snapshot.B or 0) > 0
            return {active=active, pulse=active, value=1}
        end, outputs={"other"}}
    }, {higher={kind="lua",path="higher"}, lower={kind="lua",path="lower"}, other={kind="lua",path="other"}})
    local events=step(0,{LB=1,A=1,B=1})
    check(#events == 2 and events[1].target == "higher" and events[2].target == "other" and evaluations == 0,
        "watch-only script evaluated or emitted output despite higher priority consumption")
    check(#step(.1,{A=1}) == 0 and evaluations == 0, "watch-only script bypassed consumption while its key was still held")
    check(#step(.2,{}) == 0, "consumed script emitted a release output")
    events=step(.3,{A=1})
    check(#events == 1 and events[1].target == "lower", "watch-only script did not rearm after physical release")
end

do
    local _,_,step=rig({
        {id="script", watch={"A"}, consume=true, priority=10, evaluate=function(_,snapshot)
            local active=(snapshot.A or 0)>0
            return {active=active,pulse=active,reserve=active,value=1}
        end, outputs={"script"}},
        {id="single",keys={"A"},trigger="press",outputs={"single"}}
    },{script={kind="lua",path="script"},single={kind="lua",path="single"}})
    local events=step(0,{A=1})
    check(#events == 1 and events[1].target == "script", "consume-all ignored a script's watched input")
end


do
    local _,_,step=rig({
        {id="tap",input_group="split",keys={"J"},trigger="tap",seconds=.3,consume=true,outputs={"tap"}},
        {id="hold",input_group="split",keys={"J"},trigger="hold",seconds=.3,consume=true,outputs={"hold"}},
        {id="native",keys={"J"},trigger="press",outputs={"native"}}
    },{tap={kind="event",tag="tap"},hold={kind="event",tag="hold"},native={kind="event",tag="native"}})
    check(#step(0,{J=1})==0,"split input must reserve without triggering native input")
    local e=step(.1,{})
    check(#e==1 and e[1].target=="tap","consuming tap prevented paired tap")
    step(.2,{J=1})
    e=step(.51,{J=1})
    check(#e==1 and e[1].target=="hold","consuming tap prevented paired hold")
    check(#step(.6,{})==0,"held split input also emitted tap")
end

do
    local router,_,step=rig({
        {id="original",input_group="original",keys={"J"},trigger="press",consume=true,priority=1,outputs={"first"}},
        {id="rebound",input_group="original",keys={"J"},trigger="press",consume=true,priority=1,outputs={"second"}},
        {id="unrelated",keys={"J"},trigger="press",outputs={"unrelated"}}
    },{first={kind="event",tag="first"},second={kind="event",tag="second"},unrelated={kind="event",tag="unrelated"}})
    local seen={}
    for _,event in ipairs(step(0,{J=1})) do seen[event.target]=true end
    check(router.consumed.J=="original" and seen.first and seen.second and not seen.unrelated,
        "split outputs must share the consumed input and block unrelated bindings")
end

do
    local _,_,step=rig({{id="positive",axis="X",axis_direction="positive",trigger="axis",outputs={"a"}}})
    check(#step(0,{X=-1})==0,"positive axis accepted negative direction")
    check(step(.1,{X=1})[1].phase=="started","positive axis rejected positive direction")
end

do
    local _,_,step=rig({
        {id="keyboard",keys={"G"},trigger="down",outputs={"first","second"}},
        {id="controller",keys={"Gamepad_X"},trigger="down",outputs={"second"}}
    },{first={kind="move",move_id="move:release",tag="release"},
        second={kind="move",move_id="move:release",tag="release"}})
    check(#step(0,{G=1,Gamepad_X=1})==1,
        "Multiple outputs and bindings for one complete move must share one request per frame")
    check(#step(.1,{G=1,Gamepad_X=1})==1,
        "A held complete move must keep requesting activation after the initial pulse")
    check(#step(.2,{Gamepad_X=1})==1,
        "Releasing one source must preserve another source's complete-move requests")
    check(#step(.3,{})==0 and #step(.4,{})==0,
        "Releasing the final source must stop complete-move requests immediately")
end

do
    for _,kind in ipairs({"press","tap","release"}) do
        local _,backend,step=rig({{id="once",keys={"G"},trigger=kind,outputs={"move"}}},
            {move={kind="move",move_id="move:once",tag="once"}})
        local requests=0
        for _,frame in ipairs({{0,{G=1}},{.1,{G=1}},{.2,{}},{.3,{}}}) do
            requests=requests+#step(frame[1],frame[2])
        end
        check(requests==(kind == "press" and 2 or 1),
            "Complete-move press repeats while held; tap and release remain single requests: " .. kind)
    end
end

do
    local _,_,step=rig({{id="held",keys={"G"},trigger="hold",seconds=.3,outputs={"move"}}},
        {move={kind="move",move_id="move:held",tag="held"}})
    check(#step(0,{G=1})==0 and #step(.29,{G=1})==0,
        "A complete move on hold must wait for the configured threshold")
    check(#step(.3,{G=1})==1 and #step(.4,{G=1})==1,
        "A qualified hold must continue sending complete-move requests")
    check(#step(.5,{})==0,"Releasing a hold must stop complete-move requests")
end

do
    for _, reversed in ipairs({false,true}) do
        local paid={id="paid",keys={"G"},trigger="down",outputs={"paid"}}
        local free={id="free",keys={"H"},trigger="down",bypass_resources=true,when="allowed",outputs={"free"}}
        local _,_,step=rig(reversed and {free,paid} or {paid,free}, {
            paid={kind="move",move_id="move:release",tag="release"},
            free={kind="move",move_id="move:release",tag="release"}})
        local e=step(0,{G=1},{allowed=true})
        check(#e==1 and not e[1].bypass_resources,"An ordinary move must retain its resource cost")
        e=step(.1,{G=1,H=1},{allowed=true})
        check(#e==2 and e[1].bypass_resources~=e[2].bypass_resources,"Different move resource policies retain independent requests")
        e=step(.2,{H=1},{allowed=true})
        check(#e==1 and e[1].bypass_resources,"A bypass move must work independently")
        e=step(.3,{G=1,H=1},{allowed=false})
        check(#e==1 and not e[1].bypass_resources,"An ineligible binding must not bypass another move's resource cost")
        e=step(.4,{G=1},{allowed=true})
        check(#e==1 and not e[1].bypass_resources,"Releasing the bypass key must restore ordinary resource costs")
        check(#step(.5,{},{allowed=true})==0,"Merged move requests must stop when both keys release")
    end
end

do
    for _,kind in ipairs({"action","move"}) do
        for _,reversed in ipairs({false,true}) do
            local ordinary={id="ordinary",keys={"G"},outputs={"shared"}}
            local tuned={id="tuned",keys={"H"},damage_multiplier=3,startup_speed=2,recovery_speed=4,outputs={"shared"}}
            local target={kind=kind,path="shared",move_id="shared",tag="shared",value_type="bool"}
            local _,_,step=rig(reversed and {tuned,ordinary} or {ordinary,tuned},{shared=target})
            local e=step(0,{G=1,H=1})
            if kind=="action" then
                check(#e==1 and e[1].settings==(reversed and tuned or ordinary),"One native action retains its highest-priority binding's complete policy")
            else
                check(#e==2 and e[1].settings==(reversed and tuned or ordinary) and e[2].settings==(reversed and ordinary or tuned),
                    "Different complete-move policies remain separate activation requests")
            end
            e=step(.1,{G=1})
            check(#e==1 and e[1].settings==ordinary,"Releasing the tuned source restores ordinary parameters for "..kind)
        end
        local low={id="low",keys={"G"},priority=1,damage_multiplier=2,outputs={"shared"}}
        local high={id="high",keys={"H"},priority=2,damage_multiplier=.5,startup_speed=3,recovery_speed=.25,outputs={"shared"}}
        local _,_,step=rig({low,high},{shared={kind=kind,path="shared",move_id="shared",tag="shared",value_type="bool"}})
        local e=step(0,{G=1,H=1})
        check(#e==(kind=="action" and 1 or 2) and e[1].settings==high,"Conflicting tuning follows binding priority without stacking or maximizing values")
    end
end
do
    local router,backend=rig({{id="old",keys={"K"},outputs={"a"}}})
    local sampled=0
    function backend:snapshot(keys)
        sampled=sampled+1
        check(#keys==1 and keys[1]=="J","reconfiguration must sample the replacement's input keys")
        return {J=1}
    end
    local replacement=router:reconfigure({targets=router.config.targets,
        bindings={{id="new",keys={"J"},trigger="press",outputs={"a"}}}},nil,{})
    replacement:step(0,{J=1},{})
    check(sampled==1 and #backend.events==0,"reconfiguration samples once and suppresses a newly held press")
    replacement:step(.1,{},{})
    replacement:step(.2,{J=1},{})
    check(#backend.events==1,"a replacement binding rearms after physical release")
end
do
    local source={}
    local function binding() return {id="repeat",keys={"K"},trigger="pulse",interval=.2,source_binding=source,outputs={"a"}} end
    local first={kind="action",path="attack"}
    local router,backend,step=rig({binding()},{a=first})
    step(0,{});step(.01,{K=1})
    local state=router.rules[1].state
    local second={kind="action",path="attack"}
    router=router:reconfigure({targets={a=second},bindings={binding()}},{K=1},{})
    check(router.rules[1].state==state,"a native target replacement must preserve the same logical repeat")
    backend.events={};router:step(.22,{K=1},{})
    check(#backend.events==1 and backend.events[1].phase=="started","a continued legal hold stopped repeating after native target replacement")
    source={}
    router=router:reconfigure({targets={a=second},bindings={binding()}},{K=1},{})
    backend.events={};router:step(.5,{K=1},{})
    check(#backend.events==1 and backend.events[1].phase=="completed","a new logical repeat replayed a held key through an unchanged target")
    backend.events={};router:step(.6,{K=1},{})
    check(#backend.events==0,"a new logical repeat did not keep waiting for release")
    router:step(.7,{},{});router:step(.8,{K=1},{})
    check(#backend.events==1 and backend.events[1].phase=="started","a new logical repeat failed to rearm after physical release")
end
do
    local source={}
    local target={kind="action",path="attack"}
    local otherTarget={kind="action",path="other",resume_continuous=true}
    local function config(pending)
        return {targets={a=target,other=otherTarget},bindings={
            {id="repeat",keys={"K"},trigger="pulse",interval=.2,consume=true,priority=10,
                source_binding=source,pending_outputs=pending,outputs=pending and {} or {"a"}},
            {id="other",keys={"K"},outputs={"other"}}}}
    end
    local initial=config(false)
    local router,backend,step=rig(initial.bindings,initial.targets)
    local releases=0
    function backend:release_reserved_input(key) check(key=="K","released another pending consumer's key");releases=releases+1 end
    step(0,{});step(.01,{K=1})
    router=router:reconfigure(config(true),{K=1},{})
    backend.events={};router:step(.05,{K=1},{})
    local continued=0
    for _,event in ipairs(backend.events) do
        if event.phase~="completed" and event.phase~="canceled" then
            check(event.target=="other","a dormant repeat dispatched its unavailable output")
            continued=continued+1
        end
    end
    check(releases==1 and continued==1,"an output-less pending repeat consumed or retained its old key reservation")
end
do
    local source={}
    local target={kind="action",path="deflect"}
    local function config(pending)
        return {targets={a=target},bindings={{id="deflect",keys={"K"},trigger="pulse",interval=.001,
            source_binding=source,pending_outputs=pending,outputs=pending and {} or {{target="a",pulse=true}}}}}
    end
    local initial=config(false)
    local router,backend,step=rig(initial.bindings,initial.targets)
    step(0,{K=1});step(.01,{K=1})
    check(router.rules[1].state.pending_output_pulse,"deflect fixture did not queue its next press during a native release frame")
    router=router:reconfigure(config(true),{K=1},{})
    router:step(.02,{},{});router=router:reconfigure(config(false),{},{})
    backend.events={};router:step(.03,{},{})
    check(#backend.events==0,"restoring a missing mapping replayed a queued pulse after its key was released")
end
for _,kind in ipairs({"move","ability","action"}) do
    local ordinary={id="ordinary",keys={"G"},outputs={"shared"}}
    local armor={id="armor",keys={"H"},priority=1,super_armor=true,outputs={"shared"}}
    local invincible={id="invincible",keys={"J"},priority=2,invincible=true,outputs={"shared"}}
    local _,_,step=rig({ordinary,armor,invincible},{shared={kind=kind,path="shared",move_id="shared",tag="shared"}})
    local events=step(0,{G=1,H=1,J=1})
    check(#events==(kind=="action" and 1 or 3),"different protection policies must remain separate activation requests")
    check(events[1].settings==invincible,"protection policy follows binding priority")
    step(.05,{})
    events=step(.1,{G=1,H=1})
    check(#events==(kind=="action" and 1 or 2) and events[1].settings==armor,"removing invincibility does not donate it to another binding")
    step(.15,{})
    events=step(.2,{G=1})
    check(#events==1 and events[1].settings==ordinary,"ordinary binding retains unmodified protection settings")
end
for _,trigger in ipairs({"press","pulse"}) do
    local _,_,step=rig({{id="deflect",keys={"K"},trigger=trigger,interval=.2,outputs={{target="a",pulse=true}}}})
    check(step(0,{K=1})[1].phase=="started","an explicit pulse must start normally")
    check(step(.05,{K=1})[1].phase=="completed","a pulse must have its native release frame")
    check(#step(.1,{K=1})==0,"continuous deflect must not override a chosen single press or pulse interval")
    local events=step(.2,{K=1})
    check(trigger=="pulse" and #events==1 and events[1].phase=="started" or trigger=="press" and #events==0,
        "explicit triggers must retain their repeat policy")
    step(.3,{})
    check(step(.4,{K=1})[1].phase=="started","a released pulse must rearm for a fresh physical press")
end
do
    local router,_,step=rig({
        {id="first",keys={"K"},trigger="press",outputs={{target="a",pulse=true}}},
        {id="second",keys={"J"},trigger="press",outputs={{target="a",pulse=true},"extra"}}
    },{a={kind="action",path="a"},extra={kind="action",path="extra"}})
    check(step(0,{K=1})[1].phase=="started","first independent press starts immediately")
    local events=step(.01,{K=1,J=1})
    check(#events==2 and events[1].target=="extra" and events[2].phase=="completed",
        "a staggered single press must leave the shared native release frame and preserve other outputs")
    events=step(.02,{})
    check(#events==2 and events[1].target=="a" and events[1].phase=="started",
        "a queued single press must execute once after the shared release frame")
    check(step(.03,{})[1].phase=="completed" and #step(.04,{})==0,"queued presses must release without repeating")
    step(.05,{K=1});step(.06,{J=1});router:reset(true)
    check(#step(.07,{})==0,"reset must discard queued pulses")
end
for _,default in ipairs({false,true}) do
    local _,_,step=rig({{id="mixed",keys={"G"},trigger="press",default_trigger=default,
        outputs={"move","ability","once","a"}}},{move={kind="move",move_id="move",tag="move"},
        ability={kind="ability",tag="ability"},once={kind="event",tag="once"},a={kind="action",path="a"}})
    check(#step(0,{G=1})==4,"a fresh mixed binding must request every output")
    for frame=1,20 do
        local events=step(frame/60,{G=1})
        local expected=(default and 2 or 1)+(frame==1 and 1 or 0)
        check(#events==expected and events[1].target=="move",
            "held default abilities must repeat alongside moves without replaying single outputs")
    end
    check(#step(1,{})==0,"mixed move and ability requests must stop on release")
end
do
    local _,_,step=rig({{id="mixed-repeat",keys={"K"},trigger="pulse",interval=.15,
        outputs={{target="deflect",pulse=true},{target="stance",hold_repeat=true},"move","ability","a","once"}}},
        {deflect={kind="action",path="deflect"},stance={kind="action",path="stance"},
            move={kind="move",move_id="move",tag="move"},ability={kind="ability",tag="ability"},
            a={kind="action",path="a"},once={kind="event",tag="once"}})
    for _,sample in ipairs({{0,true},{.05,false},{.10,false},{.15,true},{.20,false},{.30,true}}) do
        local events=step(sample[1],{K=1})
        local active={}
        for _,event in ipairs(events) do
            if event.phase=="started" or event.phase=="triggered" then active[event.target]=true end
        end
        check(active.stance==true,"mixed repeat failed to maintain its paired stance")
        for _,name in ipairs({"deflect","move","ability","a","once"}) do
            check((active[name]==true)==sample[2],"mixed repeat ignored the interval for " .. name .. " at " .. sample[1])
        end
    end
    for _,event in ipairs(step(.31,{})) do
        check(event.phase=="completed","mixed repeat requested an output after release")
    end
    check(#step(.4,{})==0,"released mixed repeat continued dispatching")
end

for _,retained in ipairs({false,true}) do
    local router,_,step=rig({
        {id="first-repeat",keys={"K"},trigger="pulse",interval=.15,
            outputs={{target="deflect",pulse=true},{target="stance",hold_repeat=true}}},
        {id="second-repeat",keys={"J"},trigger="pulse",interval=.15,
            outputs={{target="deflect",pulse=true},{target="stance",hold_repeat=true}}}
    },{deflect={kind="action",path="deflect"},stance={kind="action",path="stance"}})
    step(0,{K=1});step(.01,{K=1,J=1})
    check(router.rules[2].state.pending_output_pulse,"staggered repeat did not queue its shared Deflect pulse")
    local events=step(.02,retained and {J=1} or {})
    local pressed,held=false,false
    for _,event in ipairs(events) do
        if event.target=="deflect" and event.phase=="started" then pressed=true end
        if event.target=="stance" and event.phase=="triggered" then held=true end
    end
    check(pressed==retained and held==retained,"queued repeat outlived its source or lost its paired stance")
    check(not router.rules[2].state.pending_output_pulse,"queued repeat remained pending after delivery or release")
    events=step(.03,{})
    for _,event in ipairs(events) do check(event.phase=="completed","released repeat dispatched a delayed press") end
    check(#step(.04,{})==0,"staggered repeats continued after all sources released")
end

do
    local router,_,step=rig({{id="repeat",keys={"K"},trigger="pulse",interval=.15,when="allowed",
        outputs={{target="deflect",pulse=true},{target="stance",hold_repeat=true}}}},
        {deflect={kind="action",path="deflect"},stance={kind="action",path="stance"}})
    check(#step(0,{K=1},{allowed=true})==2,"repeat did not start both defense inputs")
    local events=step(.05,{K=1},{allowed=true})
    local held,released=false,false
    for _,event in ipairs(events) do
        if event.target=="stance" and event.phase=="triggered" then held=true end
        if event.target=="deflect" and event.phase=="completed" then released=true end
    end
    check(held and released,"repeat failed to hold stance through the Deflect release frame")
    events=step(.06,{K=1},{allowed=false})
    check(#events==1 and events[1].target=="stance" and events[1].phase=="canceled",
        "condition failure retained repeating defense")
    check(#step(.07,{K=1},{allowed=false})==0,"blocked repeat restarted its held output")
    events=step(.08,{K=1},{allowed=true})
    check(#events==1 and events[1].target=="stance" and events[1].phase=="started",
        "restored qualification failed to resume defense between clicks")
    router:resume({K=1},{allowed=true})
    events=step(.09,{K=1},{allowed=true})
    check(#events==1 and events[1].target=="stance" and events[1].phase=="completed",
        "suspension retained repeating defense while waiting for release")
end
for _,setting in ipairs({{"attack_speed",3},{"recovery_mode","input"},{"recovery_delay",.4},{"recovery_blend",.3}}) do
    for _,reversed in ipairs({false,true}) do
        local first={id="first",keys={"G"},outputs={"shared"}}
        local second={id="second",keys={"H"},outputs={"shared"}}
        second[setting[1]]=setting[2]
        local _,_,step=rig(reversed and {second,first} or {first,second},
            {shared={kind="move",path="shared",move_id="shared",tag="shared"}})
        local events=step(0,{G=1,H=1})
        check(#events==2 and events[1].settings~=events[2].settings,
            "independent attack/recovery settings must not merge complete-move requests: "..setting[1])
    end
end
print("RouterTests: " .. count .. " assertions passed")
