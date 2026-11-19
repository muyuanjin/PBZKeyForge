local Burst = {}
Burst.__index = Burst

local ability = "/PBZCombatAsset/ActorData/Players/Hun/Abilities/XieShan/GA_Hun_XieShan_DB.GA_Hun_XieShan_DB_C"
local functions = ability..":"
local weapons = "/Script/SGameCombatSystem.CharacterWeaponsComponent:"
local combinations = {"Fire_Fire", "Ice_Ice", "Lightning_Lightning", "Fire_Ice", "Fire_Lightning", "Lightning_Ice"}
local function valid(value) return value and value:IsValid() end
local function name(value) return type(value)=="string" and value or value:ToString() end

function Burst.matches(target)
    return target and (target.ability_class==ability or target.tag=="Ability.Action.Hun.Heavy.XieShan.DB")
end

function Burst.new(costs)
    local self = setmetatable({costs=costs,backend=costs.backend,records={},
        slot={TagName=FName("Weapon.Slot.Main")}},Burst)
    -- UE4SS Blueprint hooks run their first callback after the script body.
    costs:hook(functions.."SelectElementTimeline",
        function(context,fire,ice,thunder,thirdSlot,soulForged,timeline,fullCharge)
            local instance = context:get()
            local avatar = self.backend:invoke(instance,"/Script/GameplayAbilities.GameplayAbility:GetAvatarActorFromActorInfo")
            if not valid(avatar) or not valid(self.backend.pawn) or avatar:GetAddress()~=self.backend.pawn:GetAddress() then
                return
            end
            self:update_weapon(true)
            local transfer = costs.transfers[#costs.transfers]
            local source = transfer and transfer.source
            local binding = source and source.xieshan_binding
            local selected = name(timeline:get())
            if selected=="Fail" and binding and (source.bypass or #(source.restriction_bypasses or {})>0) then
                local choice = self.records[binding]
                if not choice then
                    local index = math.random(thirdSlot:get() and 13 or 6)
                    local combination = index==13 and "Lightning_Fire_Ice" or combinations[(index-1)%6+1]
                    choice = {timeline=combination..(soulForged:get() and "_Enhanced" or "_Normal"),
                        full=index>6 and index<13}
                end
                timeline:set(FName(choice.timeline))
                fullCharge:set(choice.full)
                self.records = {[binding]=choice}
            elseif selected~="Fail" then
                self.records = binding and {[binding]={timeline=selected,full=fullCharge:get()}} or {}
            end
        end)
    -- Reflected equipment edits are observed immediately; native switches are
    -- also observed in update and before the next burst reads its marks.
    for _,method in ipairs({"SetCurrentWeapon","SetSlotWeapon"}) do
        costs:hook(weapons..method,function() end,function()
            if next(self.records) then self:update_weapon(true) end
        end)
    end
    return self
end

function Burst:update_weapon(full)
    if not valid(self.component) then
        self.component = self.backend:invoke(self.backend.pawn,"/Script/Engine.Actor:GetComponentByClass",
            self.backend:object("/Script/SGameCombatSystem.CharacterWeaponsComponent"))
    end
    local index,config
    if valid(self.component) then
        index = self.backend:invoke(self.component,weapons.."GetCurrentWeaponIndex",self.slot,false)
        if not full and self.index==index then return end
        local output = {}
        if index>=0 and self.backend:invoke(self.component,weapons.."GetSlotWeapon",self.slot,index,output)
            and valid(output.WeaponConfig) then config=output.WeaponConfig:GetAddress() end
    end
    if self.index~=index or self.config~=config then self.records={} end
    self.index,self.config = index,config
end

function Burst:update()
    if next(self.records) then self:update_weapon() end
end

return Burst
