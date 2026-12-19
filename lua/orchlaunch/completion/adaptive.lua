-- Per-project learning from accepted clangd completions. Scores remain bounded
-- so the fuzzy matcher and clangd's contextual relevance still influence order.
local M = {}
local config = require("orchlaunch.config")
local cache = {}
local limit = 512

local function history_path(root)
    return vim.fs.joinpath(vim.fn.stdpath("state"), "orchlaunch", "completion", vim.fn.sha256(root or "") .. ".json")
end

local function key(item)
    return item._orchlaunch_history_key
        or vim.json.encode({
            item.label or "",
            item.kind or 0,
            item.detail or "",
            type(item.labelDetails) == "table" and item.labelDetails.description or "",
        })
end

local function load(root)
    local path = history_path(root)
    local stat = vim.uv.fs_stat(path)
    local stamp = stat and (stat.mtime.sec .. ":" .. stat.mtime.nsec .. ":" .. stat.size) or "missing"
    if not cache[path] or cache[path].stamp ~= stamp then
        cache[path] = { stamp = stamp, data = config.load(path) or {} }
    end
    return cache[path].data, path
end

M.key = key

function M.history(root)
    return (load(root))
end

function M.record(root, item, attempt)
    if not root or root == "" or type(item) ~= "table" then
        return
    end
    local path = history_path(root)
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    local lock = path .. ".lock"
    local fd = vim.uv.fs_open(lock, "wx", 384)
    if not fd then
        local stat = vim.uv.fs_stat(lock)
        if stat and os.time() - stat.mtime.sec > 30 then
            vim.uv.fs_unlink(lock)
        end
        if (attempt or 0) < 10 then
            vim.defer_fn(function()
                M.record(root, item, (attempt or 0) + 1)
            end, 50)
        end
        return
    end
    local records = config.load(path) or {}
    local id = key(item)
    local previous = type(records[id]) == "table" and records[id] or {}
    records[id] = { count = math.min(10000, (tonumber(previous.count) or 0) + 1), last = os.time() }
    local keys = vim.tbl_keys(records)
    table.sort(keys, function(a, b)
        local left = type(records[a]) == "table" and tonumber(records[a].last) or 0
        local right = type(records[b]) == "table" and tonumber(records[b].last) or 0
        return (left or 0) > (right or 0)
    end)
    for i = limit + 1, #keys do
        records[keys[i]] = nil
    end
    config.save(path, records)
    vim.uv.fs_close(fd)
    vim.uv.fs_unlink(lock)
    cache[path] = nil
end

local function normalized_type(value)
    if type(value) ~= "string" then
        return nil
    end
    value = vim.trim(value):gsub("%s+", "")
    if value == "" or value == "auto" then
        return nil
    end
    return value
end

function M.score(item, category, ctx, options)
    local bonus = 0
    if options.context ~= false then
        if ctx.member_access and category == "class_members" then
            bonus = bonus + 12
        elseif category == "local_variables" and not ctx.member_access then
            bonus = bonus + 5
        end
        if ctx.header and ctx.included_headers and ctx.included_headers[ctx.header] then
            bonus = bonus + 3
        end
    end
    if options.type_matching ~= false and ctx.expected_type then
        local expected = normalized_type(ctx.expected_type)
        local actual = normalized_type(item.detail)
        if expected and actual and expected == actual then
            bonus = bonus + 12
        end
    end
    if options.active_target ~= false and ctx.target_member then
        bonus = bonus + 8
    end
    local record = ctx.history and ctx.history[key(item)]
    if type(record) == "table" then
        if options.frequency ~= false then
            bonus = bonus + math.min(12, math.floor(3 * math.log(1 + math.max(0, tonumber(record.count) or 0))))
        end
        if options.recency ~= false then
            local age = math.max(0, (ctx.now or os.time()) - (tonumber(record.last) or 0))
            bonus = bonus + math.floor(8 * math.exp(-age / (7 * 86400)))
        end
    end
    return bonus
end

return M
