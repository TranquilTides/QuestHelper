--[[
* QuestHelper - what the player owns (key items and items), for step detection.
*
* Licensed under the GNU GPL v3 (see LICENSE).
--]]

local owned = {
    ki_by_name   = nil,  -- [lower name] = key item id (built once from the game's resources)
    item_by_name = {},   -- [lower name] = item id or false
    items        = {},   -- [item id] = true for items in any container
    last_scan    = 0,
};

local MAX_KEY_ITEM_ID = 4096;   -- GUESS: upper bound for key item ids in the client resources
local MAX_CONTAINER   = 16;     -- inventory, safe, storage, locker, satchel, sack, case, wardrobes...

local function build_key_items()
    owned.ki_by_name = {};
    local rm = AshitaCore:GetResourceManager();
    for id = 0, MAX_KEY_ITEM_ID do
        local ok, name = pcall(function () return rm:GetString('keyitems.names', id); end);
        if (ok and type(name) == 'string' and name ~= '') then
            owned.ki_by_name[name:lower()] = id;
        end
    end
end

--[[
* Rescans containers at most every couple of seconds.
--]]
function owned.refresh(force)
    local now = os.time();
    if (not force and now - owned.last_scan < 2) then
        return;
    end
    owned.last_scan = now;

    local items = {};
    pcall(function ()
        local inv = AshitaCore:GetMemoryManager():GetInventory();
        for c = 0, MAX_CONTAINER do
            local max = inv:GetContainerCountMax(c) or 0;
            for i = 0, max - 1 do
                local it = inv:GetContainerItem(c, i);
                if (it ~= nil and it.Id ~= 0 and it.Id ~= 65535) then
                    items[it.Id] = true;
                end
            end
        end
    end);
    owned.items = items;
end

--[[
* Returns 'key item', 'item' or nil for a wiki link name.
--]]
function owned.owns(name)
    if (type(name) ~= 'string' or name == '') then
        return nil;
    end
    local lname = name:lower();

    if (owned.ki_by_name == nil) then
        build_key_items();
    end
    local ki = owned.ki_by_name[lname];
    if (ki ~= nil) then
        local ok, has = pcall(function ()
            return AshitaCore:GetMemoryManager():GetPlayer():HasKeyItem(ki);
        end);
        if (ok and has) then
            return 'key item';
        end
        return nil;
    end

    local id = owned.item_by_name[lname];
    if (id == nil) then
        id = false;
        local ok, item = pcall(function ()
            return AshitaCore:GetResourceManager():GetItemByName(name, 0);
        end);
        if (ok and item ~= nil and item.Id ~= nil and item.Id ~= 0) then
            id = item.Id;
        end
        owned.item_by_name[lname] = id;
    end
    if (id and owned.items[id]) then
        return 'item';
    end
    return nil;
end

return owned;
