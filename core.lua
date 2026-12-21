local addonName, ns = ...
RT = ns
ReagentTracker = RT

local defaults = {
    enabled = {},
    showExpansion = {},
    goals = {},
    iconSize = 32,
    counterFontSize = 12,
    nameFontSize = 14,
    detailScale = 1,
    detailFontSize = 12,
    showNames = true,
    showCountOnIcon = true,
    showCountInName = true,
    orientation = "Vertical",
    textPosition = "Right",
    scale = 1,
    locked = false,
    spacing = 6,
    position = { point = "CENTER", relativePoint = "CENTER", x = 0, y = 0 },
}

local function CopyDefaults(src, dst)
    if type(dst) ~= "table" then dst = {} end
    for k, v in pairs(src) do
        if type(v) == "table" then
            dst[k] = CopyDefaults(v, dst[k])
        elseif dst[k] == nil then
            dst[k] = v
        end
    end
    return dst
end

-- Profile settings are account-wide. Each character selects its own profile.
-- Inventory and character visibility remain outside profiles.
local PROFILE_KEYS = {
    "enabled", "showExpansion", "goals", "iconSize", "counterFontSize",
    "nameFontSize", "detailScale", "detailFontSize", "showNames",
    "showCountOnIcon", "showCountInName", "orientation", "textPosition",
    "scale", "locked", "spacing", "position",
}

local function DeepCopy(value)
    if type(value) ~= "table" then return value end
    local copy = {}
    for k, v in pairs(value) do copy[k] = DeepCopy(v) end
    return copy
end

local function NewProfile(source)
    local profile = {}
    for _, key in ipairs(PROFILE_KEYS) do
        local value = source and source[key]
        if value == nil then value = defaults[key] end
        profile[key] = DeepCopy(value)
    end
    return profile
end

local function AttachSharedData(profile)
    -- __index is reconstructed on login, never serialized as SavedVariables.
    return setmetatable(profile, {
        __index = function(_, key)
            if key == "charData" or key == "warbandItems" or key == "charSettings" then
                return RT.profileRoot[key]
            end
        end,
    })
end

function RT:InitializeProfiles()
    local root = ReagentTrackerDB or {}
    ReagentTrackerDB = root
    root.charData = root.charData or {}
    root.warbandItems = root.warbandItems or {}
    root.charSettings = root.charSettings or {}
    root.characterProfiles = root.characterProfiles or {}
    if not root.profiles then
        -- Preserve existing pre-profile settings on first upgrade.
        root.profiles = { Default = NewProfile(root) }
    end
    if not root.profiles.Default then
        root.profiles.Default = NewProfile()
    end
    self.profileRoot = root
    local charKey = UnitName("player") .. "-" .. GetRealmName()
    root.charSettings[charKey] = root.charSettings[charKey] or { visible = true }
    self.charDb = root.charSettings[charKey]
    local selected = root.characterProfiles[charKey] or "Default"
    if not root.profiles[selected] then selected = "Default" end
    root.characterProfiles[charKey] = selected
    self.activeProfile = selected
    self.db = AttachSharedData(CopyDefaults(defaults, root.profiles[selected]))
end

function RT:GetProfileNames()
    local names = {}
    if not self.profileRoot then return names end
    for name in pairs(self.profileRoot.profiles) do names[#names + 1] = name end
    table.sort(names)
    return names
end

function RT:ActivateProfile(name)
    local root = self.profileRoot
    if not root or not root.profiles[name] then return false end
    local charKey = UnitName("player") .. "-" .. GetRealmName()
    root.characterProfiles[charKey] = name
    self.activeProfile = name
    self.db = AttachSharedData(CopyDefaults(defaults, root.profiles[name]))
    if self.frame then
        local p = self.db.position
        self.frame:ClearAllPoints()
        self.frame:SetPoint(p.point, UIParent, p.relativePoint, p.x, p.y)
    end
    if self.UpdateTracker then self:UpdateTracker() end
    if self.RefreshOptions then self:RefreshOptions() end
    return true
end

function RT:CreateProfile(name)
    if not self.profileRoot or type(name) ~= "string" then return false end
    name = name:match("^%s*(.-)%s*$")
    if name == "" or #name > 40 or self.profileRoot.profiles[name] then return false end
    self.profileRoot.profiles[name] = NewProfile(self.db)
    return self:ActivateProfile(name)
end

function RT:CopyProfile(sourceName, targetName)
    local root = self.profileRoot
    if not root or not root.profiles[sourceName] or not root.profiles[targetName] then return false end
    if sourceName == targetName then return false end
    -- Rewrite the existing table, so other characters sharing it stay in sync.
    local target = root.profiles[targetName]
    local replacement = NewProfile(root.profiles[sourceName])
    for _, key in ipairs(PROFILE_KEYS) do target[key] = replacement[key] end
    if targetName == self.activeProfile then self:ActivateProfile(targetName) end
    return true
end

function RT:DeleteProfile(name)
    local root = self.profileRoot
    if not root or name == "Default" or not root.profiles[name] then return false end
    root.profiles[name] = nil
    for charKey, selected in pairs(root.characterProfiles) do
        if selected == name then root.characterProfiles[charKey] = "Default" end
    end
    if self.activeProfile == name then self:ActivateProfile("Default") end
    return true
end

RT.ItemMap = {} 

local function BuildItemMap(tab)
    for _, entry in pairs(tab) do
        if type(entry) == "table" then
            if type(entry[1]) == "number" then

                for _, id in ipairs(entry) do RT.ItemMap[id] = true end
            else
                BuildItemMap(entry)
            end
        elseif type(entry) == "number" then
            RT.ItemMap[entry] = true
        end
    end
end

local function UpdateItemData(charKey, id)
    if not id then return end
    if not RT.db or not RT.db.charData then return end
    RT.db.charData[charKey] = RT.db.charData[charKey] or { items = {}, bankItems = {} }
    RT.db.charData[charKey].items = RT.db.charData[charKey].items or {}
    RT.db.charData[charKey].bankItems = RT.db.charData[charKey].bankItems or {}
    
    local bags = C_Item.GetItemCount(id, false, false, false, false) or 0
    local totalWithBank = C_Item.GetItemCount(id, true, false, false, false) or 0
    local personalBank = totalWithBank - bags

    RT.db.charData[charKey].items[id] = (bags > 0) and bags or nil
    RT.db.charData[charKey].bankItems[id] = (personalBank > 0) and personalBank or nil
    
    RT.profileRoot.warbandItems = RT.profileRoot.warbandItems or {}
    local totalWithWarband = C_Item.GetItemCount(id, true, false, true, true) or 0
    local warbandOnly = totalWithWarband - totalWithBank
    RT.db.warbandItems[id] = (warbandOnly > 0) and warbandOnly or nil
end

local function SyncAllItems(immediate)
    if not RT.db or not RT.db.charData or not RT_REAGENTS then return end
    
    local charKey = UnitName("player") .. "-" .. GetRealmName()
    RT.db.charData[charKey] = RT.db.charData[charKey] or { items = {}, bankItems = {} }
    
    local idsToUpdate = {}
    for id in pairs(RT.ItemMap) do
        table.insert(idsToUpdate, id)
    end

    if immediate then
        for i = 1, #idsToUpdate do
            UpdateItemData(charKey, idsToUpdate[i])
        end
        if RT.UpdateTracker then RT:UpdateTracker() end
        return
    end

    local index = 1
    RT._syncRunId = (RT._syncRunId or 0) + 1
    local runId = RT._syncRunId
    local function BatchUpdate()
        if runId ~= RT._syncRunId then return end
        local count = 0
        while index <= #idsToUpdate and count < 20 do
            UpdateItemData(charKey, idsToUpdate[index])
            index = index + 1
            count = count + 1
        end

        if index <= #idsToUpdate then
            C_Timer.After(0.1, BatchUpdate)
        else
            if RT.UpdateTracker then RT:UpdateTracker() end
        end
    end
    
    BatchUpdate()
end

local function SyncActiveOnly()
    local charKey = UnitName("player") .. "-" .. GetRealmName()
    if not RT.db.enabled then return end
    
    for key, isEnabled in pairs(RT.db.enabled) do
        if isEnabled then
            if type(key) == "number" then
                UpdateItemData(charKey, key)
            elseif type(key) == "string" then
                for idStr in string.gmatch(key, "(%d+)") do
                    UpdateItemData(charKey, tonumber(idStr))
                end
            end
        end
    end
end

local f = CreateFrame("Frame")
f:RegisterEvent("ADDON_LOADED")
f:RegisterEvent("PLAYER_LOGIN")
f:RegisterEvent("BAG_UPDATE_DELAYED")
f:RegisterEvent("BANKFRAME_CLOSED")
f:RegisterEvent("PLAYER_LOGOUT")
f:RegisterEvent("GET_ITEM_INFO_RECEIVED")
f:RegisterEvent("AUCTION_HOUSE_CLOSED")
f:RegisterEvent("MAIL_CLOSED")

local isThrottled = false
local itemInfoUpdatePending = false

    f:SetScript("OnEvent", function(_, event, addon)
    if event == "ADDON_LOADED" and addon == addonName then
        RT:InitializeProfiles()

        if RT_REAGENTS then
            BuildItemMap(RT_REAGENTS)
        end
    end

    if event == "PLAYER_LOGIN" then
        if not RT.db then
            RT:InitializeProfiles() 
        end

        if RT.CreateTracker then
            RT:CreateTracker()
            SyncAllItems() 
            C_Timer.After(2, function() if RT.UpdateTracker then RT:UpdateTracker() end end)
        end
    end

    if event == "BANKFRAME_CLOSED" then
        SyncAllItems() 
    end

    if event == "PLAYER_LOGOUT" then
        SyncAllItems(true)
    end


    if event == "BAG_UPDATE_DELAYED" then
        if not isThrottled and RT.db then
            isThrottled = true
            C_Timer.After(0.5, function()
                local charKey = UnitName("player") .. "-" .. GetRealmName()
                for id in pairs(RT.ItemMap) do
                    UpdateItemData(charKey, id)
                end
                
                if RT.UpdateTracker then RT:UpdateTracker() end
                isThrottled = false
            end)
        end
    end

    if event == "AUCTION_HOUSE_CLOSED" or event == "MAIL_CLOSED" then
        SyncAllItems() 
    end
    
    if event == "GET_ITEM_INFO_RECEIVED" then
        if not itemInfoUpdatePending then
            itemInfoUpdatePending = true
            C_Timer.After(0.2, function()
                itemInfoUpdatePending = false
                if RT.UpdateTracker then RT:UpdateTracker() end
            end)
        end
    end
end)

StaticPopupDialogs["RT_SET_GOAL"] = {
    text = "Enter farm goal (e.g. 100, +50 or -20):",
    button1 = "Save",
    button2 = "Cancel",
    hasEditBox = true,
    maxLetters = 15,
    OnAccept = function(self)
        local data = self.data 
        local editBox = self.EditBox or _G[self:GetName().."EditBox"]
        if editBox and data and data.key then
            local text = editBox:GetText()
            
            RT.db.goals = RT.db.goals or {}
            local currentGoal = RT.db.goals[data.key] or 0
            

            local modifier = tonumber(text:match("^[%+%-]%d+")) 
            local absoluteValue = tonumber(text) 
            
            local newGoal = 0
            
            if modifier then
                newGoal = currentGoal + modifier
            elseif absoluteValue then
                newGoal = absoluteValue
            else
                return 
            end

            if newGoal <= 0 then
                RT.db.goals[data.key] = nil
            else
                RT.db.goals[data.key] = newGoal
            end
            
            RT:UpdateTracker()
        end
    end,
    EditBoxOnEnterPressed = function(self)
        local parent = self:GetParent()
        StaticPopupDialogs["RT_SET_GOAL"].OnAccept(parent)
        parent:Hide()
    end,
    OnShow = function(self)
        local data = self.data
        local editBox = self.EditBox or _G[self:GetName().."EditBox"]
        if editBox and data and data.key then
            RT.db.goals = RT.db.goals or {}
            local currentGoal = RT.db.goals[data.key] or ""
            editBox:SetText(currentGoal)
            editBox:SetFocus()
            editBox:HighlightText()
        end
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}
