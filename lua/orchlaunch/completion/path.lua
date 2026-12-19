-- Complete raw portable path expressions while looking up their expanded
-- directories. The selected dialect defines the variables that may be used.
local config = require("orchlaunch.config")
local macros = require("orchlaunch.macros")
local M = {}

local cmake_roots = {
    { label = "sourceDir", detail = "CMake source directory" },
    { label = "sourceParentDir", detail = "parent of CMake source directory" },
    { label = "fileDir", detail = "directory of preset document" },
}

function M.expand(value, opts)
    local ctx = opts.context or {}
    local expanded
    if opts.dialect == "cmake" then
        expanded = require("orchlaunch.presets").expand(value, ctx)
    else
        -- Accept legacy {cmakeroot} expressions from dependency settings.
        if opts.legacy then
            value = value:gsub("(%$?){([%w_]+)}", function(_, name)
                return "${" .. name .. "}"
            end)
        end
        expanded = value:gsub("%${([^}]+)}", function(name)
            local env = name:match("^env:([%w_]+)$")
            if env then
                return vim.env[env] or ("${" .. name .. "}")
            end
            local resolved = macros.resolve(name, ctx)
            return resolved and resolved ~= "" and resolved or ("${" .. name .. "}")
        end)
    end
    local unresolved = expanded:match("%$[%w_]*{[^}]*}?")
    if unresolved then
        return nil, "Unknown or unavailable path variable " .. unresolved
    end
    if expanded == "~" or expanded:sub(1, 2) == "~/" then
        expanded = (vim.uv.os_homedir() or "") .. expanded:sub(2)
    end
    if expanded:find("%c") then
        return nil, "Enter a single path"
    end
    return expanded
end

function M.resolve(value, opts)
    local expanded, err = M.expand(value, opts)
    if not expanded then
        return nil, err
    end
    if not config.is_absolute(expanded) then
        expanded = vim.fs.joinpath(opts.base or vim.fn.getcwd(), expanded)
    end
    return vim.fs.normalize(expanded, { expand_env = false })
end

function M.complete(value, opts)
    local result = {}
    local allow_macros = not opts.providers or vim.tbl_contains(opts.providers, "macros")
    local allow_paths = not opts.providers or vim.tbl_contains(opts.providers, "paths")
    if value == "~" or (value:match("^%$[%w_]*{[^}]+}$") and M.resolve(value, opts)) then
        return { { word = value .. "/" } }
    end
    local prefix, partial = value:match("^(%$?{)([%w_]*)$")
    local env_prefix, env_partial = value:match("^(%$p?env{)([%w_]*)$")
    if opts.dialect ~= "cmake" then
        env_prefix, env_partial = value:match("^(%${env:)([%w_]*)$")
    end
    if env_prefix and allow_macros then
        for _, name in ipairs(require("orchlaunch.completion").env_names()) do
            if vim.startswith(name, env_partial) then
                result[#result + 1] = { word = env_prefix .. name .. "}/", menu = "Environment" }
            end
        end
        return result
    end
    if allow_macros and (prefix or value == "" or value == "$") then
        local roots = opts.dialect == "cmake" and cmake_roots or macros.paths(opts.context)
        for _, root in ipairs(roots) do
            local expression = (prefix or "${") .. root.label .. "}"
            if
                (not partial or vim.startswith(root.label, partial))
                and M.resolve(opts.legacy and expression or ("${" .. root.label .. "}"), opts)
            then
                result[#result + 1] = { word = expression .. "/", menu = root.detail }
            end
        end
        if value ~= "" then
            return result
        end
    end
    if not allow_paths then
        return result
    end
    local parent, name = value:match("^(.*[/\\])([^/\\]*)$")
    parent, name = parent or "", name or value
    local directory = M.resolve(parent, opts)
    local handle = directory and vim.uv.fs_scandir(directory)
    if not handle then
        return result
    end
    local matches = {}
    while true do
        local entry, kind = vim.uv.fs_scandir_next(handle)
        if not entry then
            break
        end
        if vim.startswith(entry, name) and (name:sub(1, 1) == "." or entry:sub(1, 1) ~= ".") then
            if kind == "link" or not kind then
                local stat = vim.uv.fs_stat(vim.fs.joinpath(directory, entry))
                kind = stat and stat.type
            end
            if
                kind == "directory"
                or (opts.kind ~= "directory" and kind == "file" and (not opts.filename or opts.filename == entry or (type(opts.filename) == "table" and vim.tbl_contains(opts.filename, entry))))
            then
                matches[#matches + 1] = parent .. entry .. (kind == "directory" and "/" or "")
            end
        end
    end
    table.sort(matches)
    for _, word in ipairs(matches) do
        result[#result + 1] = { word = word }
    end
    return result
end

return M
