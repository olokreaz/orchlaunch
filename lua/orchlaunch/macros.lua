-- One vocabulary for expansion and completion of OrchLaunch expressions.
local M = {}
local function value_of(value)
    if type(value) == "function" then
        return value()
    end
    return value
end
M.definitions = {
    { label = "workspace", detail = "project root", field = "workspace", path = true },
    { label = "orch", detail = "the .orch directory", field = "orch_dir", path = true },
    {
        label = "globalOrch",
        detail = "global OrchLaunch settings directory",
        path = true,
        get = function()
            return require("orchlaunch.global").directory()
        end,
    },
    { label = "buildDir", detail = "CMake binary directory", field = "build_dir", path = true },
    { label = "sourceDir", detail = "CMake source directory", field = "source_dir", path = true },
    { label = "cmake_dir", detail = "CMake source directory", field = "source_dir", path = true },
    { label = "cmakeroot", detail = "CMake source directory", field = "source_dir", path = true },
    { label = "conanfiledir", detail = "directory containing conanfile.txt", field = "conanfiledir", path = true },
    { label = "buildType", detail = "active build type", field = "build_type" },
    { label = "toolchain", detail = "active toolchain name", field = "toolchain" },
    { label = "target", detail = "configuration target", field = "target" },
    { label = "targetPath", detail = "built target artifact", field = "target_path" },
    { label = "targetName", detail = "configuration target name", field = "target_name" },
    {
        label = "targetDir",
        detail = "directory of the built artifact",
        path = true,
        get = function(ctx)
            local path = value_of(ctx.target_path)
            return path and path ~= "" and vim.fs.dirname(path) or nil
        end,
    },
    {
        label = "sourceParentDir",
        detail = "parent of the source directory",
        path = true,
        get = function(ctx)
            local path = value_of(ctx.source_dir)
            return path and path ~= "" and vim.fs.dirname(path) or nil
        end,
    },
    {
        label = "projectName",
        detail = "basename of workspace",
        get = function(ctx)
            return vim.fs.basename(ctx.workspace or "")
        end,
    },
    { label = "projectDir", detail = "alias of workspace", field = "workspace", path = true },
    {
        label = "userHome",
        detail = "user home directory",
        path = true,
        get = function()
            return vim.env.HOME
        end,
    },
    {
        label = "tempDir",
        detail = "system temporary directory",
        path = true,
        get = function()
            return vim.uv.os_tmpdir()
        end,
    },
    {
        label = "osName",
        detail = "operating system name",
        get = function()
            return vim.uv.os_uname().sysname
        end,
    },
}
local by_name = {}
for _, definition in ipairs(M.definitions) do
    by_name[definition.label] = definition
end
by_name.tmp = by_name.tempDir

function M.aliases(ctx)
    local options = require("orchlaunch.options").get().ui.completion or {}
    return vim.tbl_extend("force", {}, options.variables or {}, ctx and ctx.macro_aliases or {})
end

function M.resolve(name, ctx)
    ctx = ctx or {}
    local definition = by_name[name]
    if not definition then
        local alias = M.aliases(ctx)[name]
        definition = type(alias) == "string" and by_name[alias] or nil
    end
    if not definition then
        return nil, false
    end
    local value
    if definition.get then
        value = definition.get(ctx)
    else
        value = value_of(ctx[definition.field])
    end
    return value, true
end

function M.paths(ctx)
    local roots = {}
    for _, definition in ipairs(M.definitions) do
        if definition.path then
            roots[#roots + 1] = definition
        end
    end
    for name, alias in pairs(M.aliases(ctx)) do
        if by_name[alias] and by_name[alias].path and not by_name[name] then
            roots[#roots + 1] = { label = name, detail = "alias of " .. alias }
        end
    end
    return roots
end

return M
