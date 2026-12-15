local M = {}

--- Splits a query on separators while retaining C++ and dotted names.
function M.tokens(query)
    local out = {}
    for token in ((query or ""):lower()):gmatch("[%w%+%.]+") do
        out[#out + 1] = token
    end
    return out
end

--- Allows one insertion, deletion, substitution, or adjacent transposition.
local function one_edit(left, right)
    local difference = #left - #right
    if math.abs(difference) > 1 then
        return false
    end
    for at = 1, math.min(#left, #right) do
        if left:byte(at) ~= right:byte(at) then
            if difference > 0 then
                return left:sub(at + 1) == right:sub(at)
            elseif difference < 0 then
                return left:sub(at) == right:sub(at + 1)
            end
            return left:sub(at + 1) == right:sub(at + 1)
                or (left:byte(at) == right:byte(at + 1)
                    and left:byte(at + 1) == right:byte(at)
                    and left:sub(at + 2) == right:sub(at + 2))
        end
    end
    return true
end

local function token_in_name(token, name)
    if name == token then
        return 300
    end
    local at = name:find(token, 1, true)
    if at then
        return at == 1 and 220 or 150
    end
    if #token >= 4 then
        for word in name:gmatch("[%w%+%.]+") do
            if one_edit(token, word) then
                return 120
            end
        end
        if one_edit(token, name) then
            return 120
        end
    end
    if #token >= 3 then
        local position = 1
        for index = 1, #token do
            local found = name:find(token:sub(index, index), position, true)
            if not found then
                return 0
            end
            position = found + 1
        end
        return 55
    end
    return 0
end

local function token_in_description(token, description)
    local at = description:find(token, 1, true)
    local best = 0
    while at do
        local before = description:sub(at - 1, at - 1)
        if at == 1 or not before:match("%w") then
            return description:sub(at + #token, at + #token):match("%w") and 75 or 85
        end
        if #token >= 4 then
            best = 45
        end
        at = description:find(token, at + 1, true)
    end
    if best == 0 and #token >= 4 then
        for word in description:gmatch("[%w%+%.]+") do
            if one_edit(token, word) then
                return 35
            end
        end
    end
    return best
end

local function score_tokens(needle, tokens, name, description)
    name = name:lower()
    description = (description or ""):lower()
    local score = name == needle and 1000 or token_in_name(needle, name)
    local matched = 0
    for _, token in ipairs(tokens) do
        local best = math.max(token_in_name(token, name), token_in_description(token, description))
        if best > 0 then
            matched = matched + 1
            score = score + best
        end
    end
    if matched > 0 and description:find(needle, 1, true) then
        score = score + 60
    end
    return score, matched, #tokens
end

--- Scores `name`/`description` against `query`.
---
--- Every token has to match either the name or the description (AND), which
--- is what makes a two-word query precise; a literal full-query hit on the name
--- scores far higher than a per-word description hit, so names stay on top.
---@param query string
---@param name string
---@param description? string
---@return integer score sum of the best per-token hits
---@return integer matched how many tokens matched
---@return integer needed how many tokens the query had
function M.score(query, name, description)
    local needle = vim.trim((query or ""):lower())
    return score_tokens(needle, M.tokens(needle), name, description)
end

--- Ranks `names` against `query` using the catalogue scorer.
---
--- Pure, so the ordering is testable without a checkout.
---@param names string[]
---@param query string
---@return string[] matches
function M.rank(names, query)
    local needle = vim.trim((query or ""):lower())
    if needle == "" then
        return names
    end

    local tokens = M.tokens(needle)
    local scored = {}
    for order, name in ipairs(names) do
        local score, matched = score_tokens(needle, tokens, name)
        if matched > 0 then
            scored[#scored + 1] = { name = name, score = score, order = order }
        end
    end

    table.sort(scored, function(left, right)
        if left.score ~= right.score then
            return left.score > right.score
        end
        return left.order < right.order
    end)

    local out = {}
    for _, entry in ipairs(scored) do
        out[#out + 1] = entry.name
    end
    return out
end

--- Ports matching `query`, best match first.
---
--- A port qualifies when every query word hits its name or its description; if
--- no port matches all words, the ones matching most of them are returned
--- instead, so a two-word query over a small catalogue is not silent.
---@param query string
---@param limit? integer default 150
---@param index table<string, { description?: string, version?: string }>
---@return { name: string, description: string, version?: string, score: integer }[] results
---@return integer matched total matches before the limit
function M.search(query, limit, index)
    limit = limit or 150
    local needle = vim.trim((query or ""):lower())

    local entries = {}
    for name, info in pairs(index) do
        entries[#entries + 1] = {
            name = name,
            description = info.description or "",
            version = info.version,
            score = 0,
        }
    end
    table.sort(entries, function(left, right)
        return left.name < right.name
    end)

    if needle ~= "" then
        local strict, loose = {}, {}
        local tokens = M.tokens(needle)
        for _, entry in ipairs(entries) do
            local score, matched, needed = score_tokens(needle, tokens, entry.name, entry.description)
            entry.score = score
            if matched >= needed and needed > 0 then
                strict[#strict + 1] = entry
            elseif matched > 0 then
                entry.matched = matched
                loose[#loose + 1] = entry
            end
        end

        if #strict > 0 then
            table.sort(strict, function(left, right)
                if left.score ~= right.score then
                    return left.score > right.score
                end
                return left.name < right.name
            end)
            entries = strict
        else
            table.sort(loose, function(left, right)
                if left.matched ~= right.matched then
                    return left.matched > right.matched
                end
                if left.score ~= right.score then
                    return left.score > right.score
                end
                return left.name < right.name
            end)
            entries = loose
        end
    end

    local out = {}
    for position = 1, math.min(#entries, limit) do
        out[#out + 1] = entries[position]
    end
    return out, #entries
end

return M
