-- User-wide configuration. Project documents retain their own storage and only
-- override values they explicitly declare.
local config = require("orchlaunch.config")
local M = {}
local directory, cache = nil, {}
local templates = {
    settings = {},
    language_engine = {},
    toolchain = { toolchains = {} },
    external_tools = { tools = {} },
}
local lists = { toolchain = "toolchains", external_tools = "tools" }

function M.directory()
    return directory or vim.fs.joinpath(vim.fn.stdpath("config"), "orchlaunch")
end

function M.setup(path)
    local next_dir = path and vim.fs.normalize(vim.fn.fnamemodify(path, ":p"))
        or vim.fs.joinpath(vim.fn.stdpath("config"), "orchlaunch")
    if directory ~= next_dir then
        directory, cache = next_dir, {}
    end
end

function M.path(key)
    assert(templates[key], "Unknown global settings file: " .. tostring(key))
    return vim.fs.joinpath(M.directory(), key .. ".json")
end

local function read(path)
    local file = io.open(path, "rb")
    if not file then
        return nil
    end
    local text = file:read("*a")
    file:close()
    return text
end

local function validate(key, data)
    if type(data) ~= "table" or (vim.islist(data) and next(data)) then
        return false, "expected JSON object"
    end
    local field = lists[key]
    if field and data[field] ~= nil then
        local list = data[field]
        if type(list) ~= "table" or (next(list) and not vim.islist(list)) then
            return false, "expected " .. field .. " array"
        end
        local seen = {}
        for _, record in ipairs(list) do
            if type(record) ~= "table" or type(record.name) ~= "string" or record.name == "" or seen[record.name] then
                return false, "invalid or duplicate " .. field .. " name"
            end
            seen[record.name] = true
        end
    end
    return true
end

function M.get(key)
    local path = M.path(key)
    local stat = vim.uv.fs_stat(path)
    local stamp = stat and (stat.mtime.sec .. ":" .. stat.mtime.nsec .. ":" .. stat.size) or "missing"
    local old = cache[key]
    if old and old.stamp == stamp then
        return old.data
    end
    local disk = read(path)
    local data, err = config.load(path)
    if data then
        local valid
        valid, err = validate(key, data)
        if not valid then
            data = nil
        end
    end
    if not data then
        vim.notify("[orchlaunch] " .. path .. ": " .. tostring(err), vim.log.levels.ERROR)
        cache[key] =
            { stamp = stamp, disk = disk, data = old and old.data or vim.deepcopy(templates[key]), invalid = true }
    else
        cache[key] = { stamp = stamp, disk = disk, data = data }
    end
    return cache[key].data
end

function M.reload()
    local previous = vim.deepcopy(cache)
    for key in pairs(templates) do
        M.get(key)
    end
    for key, entry in pairs(cache) do
        if not previous[key] or not vim.deep_equal(previous[key].data, entry.data) then
            return true
        end
    end
    return false
end

function M.save(key, document)
    if not cache[key] then
        M.get(key)
    end
    local entry = cache[key]
    local path = M.path(key)
    if entry.invalid or read(path) ~= entry.disk then
        return false, "Global document changed or is invalid: " .. path
    end
    local valid, err = validate(key, document)
    if not valid then
        return false, err
    end
    vim.fn.mkdir(M.directory(), "p")
    local ok, save_err = config.save(path, document)
    if ok then
        cache[key] = nil
        M.get(key)
    end
    return ok, save_err
end

function M.ensure(key)
    local path = M.path(key)
    if vim.fn.filereadable(path) == 1 then
        return path
    end
    M.get(key)
    local ok, err = M.save(key, vim.deepcopy(templates[key]))
    if not ok then
        return nil, err
    end
    return path
end

function M.is_file(path)
    if not path or path == "" then
        return false
    end
    return vim.fs.dirname(vim.fs.normalize(path)) == M.directory()
        and templates[vim.fs.basename(path):gsub("%.json$", "")] ~= nil
        and path:sub(-5) == ".json"
end

--- Maps merge recursively, arrays (including empty arrays) replace as a unit.
function M.merge(base, overrides)
    if type(overrides) ~= "table" then
        return vim.deepcopy(base)
    end
    local result = vim.deepcopy(base or {})
    for key, value in pairs(overrides) do
        if
            type(value) == "table"
            and (not vim.islist(value) or next(value) == nil)
            and type(result[key]) == "table"
            and not vim.islist(result[key])
        then
            result[key] = M.merge(result[key], value)
        else
            result[key] = vim.deepcopy(value)
        end
    end
    return result
end

local path_fields = {
    toolchain = { cmake = true, c = true, cxx = true, sdk = false, sysroot = false },
    external_tools = { program = true, cwd = false },
}
local function global_record(key, record)
    local copy = vim.deepcopy(record)
    for field, tool in pairs(path_fields[key]) do
        local value = copy[field]
        if
            type(value) == "string"
            and value ~= ""
            and not config.is_absolute(value)
            and not value:match("^[~$]")
            and (not tool or value:find("[/\\]"))
        then
            copy[field] = "${globalOrch}/" .. value
        end
    end
    return copy
end

function M.named(key, local_list)
    local field = lists[key]
    local global = M.get(key)[field] or {}
    if #global == 0 then
        return local_list
    end
    local inherited, result, seen = {}, {}, {}
    for _, entry in ipairs(global) do
        inherited[entry.name] = global_record(key, entry)
    end
    for _, entry in ipairs(local_list) do
        result[#result + 1] = inherited[entry.name] and M.merge(inherited[entry.name], entry) or entry
        seen[entry.name] = true
    end
    for _, entry in ipairs(global) do
        if not seen[entry.name] then
            result[#result + 1] = inherited[entry.name]
        end
    end
    return result
end

function M.has(key, name)
    for _, item in ipairs(M.get(key)[lists[key]] or {}) do
        if item.name == name then
            return true
        end
    end
    return false
end

return M
