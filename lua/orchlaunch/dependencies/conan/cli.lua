local M = {}

local function error_text(stderr, code)
    local text = vim.trim(stderr or "")
    local reason
    for line in text:gmatch("[^\n]+") do
        if line:match("^ERROR:") then reason = line end
    end
    local last = text:match("([^\n]+)$")
    return reason or last or ("Conan exited with code %d"):format(code)
end

function M.run(executable, directory, args, json, output, done)
    local stdout, stderr = {}, {}
    local argv = vim.list_extend({ executable }, args)
    if output then output(table.concat(argv, " ") .. "\n") end
    local ok, job = pcall(vim.system, argv, {
        cwd = directory,
        text = true,
        stdout = function(_, chunk)
            if chunk then
                stdout[#stdout + 1] = chunk
                if output and not json then output(chunk) end
            end
        end,
        stderr = function(_, chunk)
            if chunk then
                stderr[#stderr + 1] = chunk
                if output then output(chunk) end
            end
        end,
    }, vim.schedule_wrap(function(result)
        local text = table.concat(stdout)
        local decoded, data
        if json and text ~= "" then decoded, data = pcall(vim.json.decode, text) end
        if result.code ~= 0 then
            done(false, error_text(table.concat(stderr), result.code), decoded and data or nil)
        elseif json and not decoded then
            done(false, "Conan returned invalid JSON")
        else
            done(true, json and data or vim.trim(text))
        end
    end))
    if not ok then return nil, tostring(job) end
    return job
end

function M.merge_list(index, payload)
    local manifest = require("orchlaunch.dependencies.conan.manifest")
    local failures = {}
    for remote, recipes in pairs(type(payload) == "table" and payload or {}) do
        if type(recipes) == "table" and type(recipes.error) == "string" then
            failures[#failures + 1] = remote .. " · " .. recipes.error
        elseif type(recipes) == "table" then
            for reference in pairs(recipes) do
                local recipe = manifest.reference(reference)
                if recipe and not recipe.range then
                    local item = index[recipe.identity] or { name = recipe.name, versions = {} }
                    index[recipe.identity] = item
                    local version = item.versions[recipe.version] or {}
                    item.versions[recipe.version] = version
                    version[remote] = true
                end
            end
        end
    end
    return failures
end

-- Conan's main, prerelease and build parts use numeric dot components where
-- possible and compare mixed tokens as strings. Trailing zeroes are equal.
local function components(value)
    local items = vim.split(value, ".", { plain = true })
    for index, item in ipairs(items) do items[index] = tonumber(item) or item end
    while items[#items] == 0 do table.remove(items) end
    return items
end

local function compare(left, right)
    for index = 1, math.max(#left, #right) do
        local a, b = left[index], right[index]
        if a ~= b then
            if a == nil then return -1 end
            if b == nil then return 1 end
            if type(a) ~= type(b) then a, b = tostring(a), tostring(b) end
            if a ~= b then return a < b and -1 or 1 end
        end
    end
    return 0
end

local function parts(version)
    local body, build = version:match("^(.*)%+([^+]*)$")
    version = body or version
    local main, pre = version:match("^(.-)%-(.*)$")
    return components(main or version), pre and components(pre), build and components(build)
end

function M.compare(a, b)
    local ma, pa, ba = parts(a)
    local mb, pb, bb = parts(b)
    local result = compare(ma, mb)
    if result ~= 0 then return result end
    if (pa == nil) ~= (pb == nil) then return pa and -1 or 1 end
    result = compare(pa or {}, pb or {})
    if result ~= 0 then return result end
    return compare(ba or {}, bb or {})
end

function M.complete_index(index)
    for _, item in pairs(index) do
        local versions = vim.tbl_keys(item.versions)
        table.sort(versions, function(a, b)
            local comparison = M.compare(a, b)
            return comparison > 0 or (comparison == 0 and a > b)
        end)
        item.order = versions
        for _, version in ipairs(versions) do
            if not version:gsub("%+.*$", ""):find("-", 1, true) then
                item.latest = version
                break
            end
        end
        item.latest = item.latest or versions[1]
    end
end

return M
