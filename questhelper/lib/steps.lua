--[[
* QuestHelper - current step detection.
*
* The game does not tell the client which step of a quest you are on, so the
* addon works it out from the wiki walkthrough:
*   - Every walkthrough step lists the things it links to (NPCs, items, key items).
*   - If you own a key item or item linked in a step, that step tells us where you are:
*       "...to receive an <Ointment>"     -> you are past this step (next step is current)
*       "Trade the <Ointment Case> to..." -> you are on this step
*   - The furthest step found wins. You can always override it by clicking a step.
*
* Licensed under the GNU GPL v3 (see LICENSE).
--]]

local steps = {};

local OBTAIN_WORDS = { 'receive', 'obtain', 'get ', 'gets ', 'given', 'give', 'gives', 'find', 'pick up', 'acquire', 'earn', 'reward', 'hand you', 'buy', 'purchase', 'drop' };
local USE_WORDS    = { 'trade', 'show', 'bring', 'deliver', 'return', 'hand over', 'use the', 'examine', 'present' };

local function contains_any(text, words)
    for _, w in ipairs(words) do
        if (text:find(w, 1, true)) then return true; end
    end
    return false;
end

-- Text of the clause leading up to position pos (since the last , . ; or "and").
local function clause_before(text, pos)
    local before = text:sub(1, pos - 1);
    local cut = 0;
    for _, sep in ipairs({ ',', '%.', ';', ' and ', ' then ' }) do
        local i = 1;
        while true do
            local s, e = before:find(sep, i);
            if (s == nil) then break; end
            if (e > cut) then cut = e; end
            i = e + 1;
        end
    end
    return before:sub(cut + 1);
end
steps.clause_before = clause_before;

--[[
* Detects the current step.
*
* @param {table} page_steps - page.steps from wiki.parse.
* @param {function} owns - owns(name) returns 'key item', 'item' or nil.
* @return {number|nil, string|nil} The current step index (may be #steps + 1 when every step looks done) and a reason.
--]]
function steps.detect(page_steps, owns)
    local best, reason = nil, nil;
    for i, st in ipairs(page_steps) do
        local lower = st.text:lower();
        local seen = {};
        for _, link in ipairs(st.links or {}) do
            local name = link:gsub('#.*$', ''):gsub('_', ' ');
            local key = name:lower();
            if (not seen[key]) then
                seen[key] = true;
                local kind = owns(name);
                if (kind ~= nil) then
                    local candidate = i + 1;
                    local pos = lower:find(key, 1, true);
                    if (pos ~= nil) then
                        local clause = clause_before(lower, pos);
                        if (contains_any(clause, USE_WORDS) and not contains_any(clause, OBTAIN_WORDS)) then
                            candidate = i;
                        end
                    end
                    if (best == nil or candidate > best) then
                        best = candidate;
                        reason = ('you have the %s %s'):format(kind, name);
                    end
                end
            end
        end
    end
    if (best ~= nil and best > #page_steps) then
        best = #page_steps;
    end
    return best, reason;
end

return steps;
