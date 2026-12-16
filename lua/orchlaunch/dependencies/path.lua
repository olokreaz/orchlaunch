local config = require("orchlaunch.config")
local M = {}

local roots = {
    { key = "workspace", label = "OrchLaunch project root", field = "workspace" },
    { key = "orch", label = ".orch configuration directory", field = "orch_dir" },
    { key = "cmakeroot", label = "Active CMake source directory", field = "source_dir" },
    { key = "sourceDir", label = "Active CMake source directory", field = "source_dir" },
    { key = "buildDir", label = "Active CMake build directory", field = "build_dir" },
    { key = "conanfiledir", label = "Directory containing conanfile.txt", field = "conanfiledir" },
}

function M.resolve(value, base, context)
    local expanded = value:gsub("(%$?){([%w_]+)}", function(dollar, name)
        for _, root in ipairs(roots) do
            if name == root.key then
                return context[root.field] or ("${" .. name .. "}")
            end
        end
        return dollar .. "{" .. name .. "}"
    end)
    local unresolved = expanded:match("%${[^}]*}?")
    if unresolved then return nil, "Unknown or unavailable path variable " .. unresolved end
    if expanded == "~" or expanded:sub(1, 2) == "~/" then
        local home = vim.uv.os_homedir()
        if not home then return nil, "Home directory is unavailable" end
        expanded = home .. expanded:sub(2)
    end
    if expanded:find("%c") then return nil, "Enter a single path" end
    if not config.is_absolute(expanded) then expanded = vim.fs.joinpath(base, expanded) end
    return vim.fs.normalize(expanded, { expand_env = false })
end

function M.complete(value, base, context, filename)
    local result = {}
    if value == "~" or (value:match("^%$?{[%w_]+}$") and M.resolve(value, base, context)) then
        return { { word = value .. "/" } }
    end
    local prefix, partial = value:match("^(%$?{)([%w_]*)$")
    if prefix or value == "" or value == "$" then
        for _, root in ipairs(roots) do
            if context[root.field] and (not partial or vim.startswith(root.key, partial)) then
                result[#result + 1] = {
                    word = (prefix or "${") .. root.key .. "}/", menu = root.label,
                }
            end
        end
        if value ~= "" then return result end
    end

    local parent, name = value:match("^(.*[/\\])([^/\\]*)$")
    parent, name = parent or "", name or value
    local directory = M.resolve(parent, base, context)
    local handle = directory and vim.uv.fs_scandir(directory)
    if not handle then return result end

    local matches = {}
    while true do
        local entry, kind = vim.uv.fs_scandir_next(handle)
        if not entry then break end
        if vim.startswith(entry, name) and (name:sub(1, 1) == "." or entry:sub(1, 1) ~= ".") then
            if kind == "link" or kind == nil then
                local stat = vim.uv.fs_stat(vim.fs.joinpath(directory, entry))
                kind = stat and stat.type
            end
            if kind == "directory" or (filename and kind == "file" and entry == filename) then
                matches[#matches + 1] = parent .. entry .. (kind == "directory" and "/" or "")
            end
        end
    end
    table.sort(matches)
    for _, word in ipairs(matches) do result[#result + 1] = { word = word } end
    return result
end

return M
