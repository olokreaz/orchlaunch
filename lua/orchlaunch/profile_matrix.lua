-- Data model for the Build Profiles view. Every cell contains ordinary CMake
-- profiles resolved against their own source directory.
local cmake = require("orchlaunch.cmake")
local profiles = require("orchlaunch.profiles")
local state = require("orchlaunch.state")
local M = {}

local default_columns = { "Debug", "Release", "RelWithDebInfo", "MinSizeRel" }

function M.sources()
    local seen, result = {}, {}
    for _, profile in ipairs(state.cmake_profiles()) do
        local source = state.cmake_source_dir(profile)
        if not seen[source] then
            seen[source] = true
            result[#result + 1] = source
        end
    end
    if #result == 0 then
        result[1] = state.cmake_source_dir()
    end
    table.sort(result)
    return result
end

function M.build(source, query)
    local rows, by_key = {}, {}
    local columns = vim.deepcopy(default_columns)
    local active = state.active_cmake_profile()
    query = (query or ""):lower()
    for _, profile in ipairs(state.cmake_profiles()) do
        local ctx = cmake.resolve_profile(profile)
        local toolchain = ctx.toolchain and ctx.toolchain.name or "Auto"
        local compiler = ctx.compilers.CXX or ctx.compilers.C or ""
        local status, errors = profiles.inspect(ctx)
        local metadata = status ~= "Conflict" and profiles.metadata(ctx) or { compilers = {} }
        local architecture = ctx.architecture or metadata.architecture or "Unknown"
        local generator = ctx.generator or metadata.generator or "Auto"
        local configuration = ctx.configuration and ctx.configuration ~= "" and ctx.configuration or "Auto"
        local search = table
            .concat({
                profile.name,
                ctx.source_dir,
                toolchain,
                compiler,
                architecture,
                generator,
                configuration,
                profile.configure_preset or "",
                profile.build_preset or "",
            }, " ")
            :lower()
        if (not source or ctx.source_dir == source) and search:find(query, 1, true) then
            local key = table.concat({ ctx.source_dir, toolchain, compiler, architecture, generator }, "\0")
            local row = by_key[key]
            if not row then
                row = {
                    source = ctx.source_dir,
                    toolchain = toolchain,
                    architecture = architecture,
                    generator = generator,
                    compiler = compiler,
                    cells = {},
                }
                rows[#rows + 1] = row
                by_key[key] = row
            end
            if not vim.tbl_contains(columns, configuration) then
                columns[#columns + 1] = configuration
            end
            local cell = row.cells[configuration] or {}
            row.cells[configuration] = cell
            cell[#cell + 1] = {
                context = ctx,
                metadata = metadata,
                name = profile.name,
                status = status,
                errors = errors,
                active = profile.name == active,
            }
        end
    end
    table.sort(rows, function(a, b)
        return table.concat({ a.source, a.toolchain, a.architecture, a.generator, a.compiler }, "\0")
            < table.concat({ b.source, b.toolchain, b.architecture, b.generator, b.compiler }, "\0")
    end)
    return { rows = rows, columns = columns, source = source }
end

local function slug(value)
    return (tostring(value):lower():gsub("[^%w%-_]+", "-"):gsub("^-+", ""):gsub("-+$", ""))
end

local function compatible(a, b)
    if profiles.canonical(a.source_dir) ~= profiles.canonical(b.source_dir) then
        return false
    end
    if a.generator ~= b.generator or not vim.deep_equal(a.compilers, b.compilers) then
        return false
    end
    local multi = a.generator and a.generator:find("Multi-Config", 1, true)
    if not multi and a.configuration ~= b.configuration then
        return false
    end
    local left, right = cmake.configure_spec(a), cmake.configure_spec(b)
    if multi then
        local function without_build_type(spec)
            spec.args = vim.tbl_filter(function(arg)
                return not arg:find("^-DCMAKE_BUILD_TYPE=")
            end, spec.args)
        end
        without_build_type(left)
        without_build_type(right)
    end
    return vim.deep_equal(left, right)
end

--- Build a draft cartesian product. A toolchain's architecture comes from its
--- real compiler/target settings; the wizard never fabricates cross compilers.
function M.generate(opts)
    local rows = {}
    for _, toolchain in ipairs(opts.toolchains or {}) do
        for _, configuration in ipairs(opts.configurations or {}) do
            local name = (toolchain == "Auto" and "Default" or toolchain) .. "-" .. configuration
            local profile = vim.deepcopy(opts.base or {})
            profile.name = name
            profile.kind = nil
            for _, kind in ipairs(require("orchlaunch.presets").kinds) do
                profile[kind .. "_preset"] = nil
            end
            local source = opts.source or state.cmake_source_dir()
            local root = state.root()
            if source == root then
                source = "${workspace}"
            elseif vim.startswith(source, root .. "/") then
                source = "${workspace}" .. source:sub(#root + 1)
            end
            profile.source_dir = source
            profile.toolchain = toolchain ~= "Auto" and toolchain or nil
            profile.generator = opts.generator
            profile.build_type = configuration ~= "Auto" and configuration or nil
            profile.build_dir = vim.fs.joinpath(opts.build_root or "${sourceDir}/build", slug(name))
            rows[#rows + 1] = { profile = profile, selected = true }
        end
    end
    return M.validate(rows)
end

--- Revalidate a preview against the current saved profiles and other included
--- drafts. A name collision is idempotent only for an equivalent profile.
function M.validate(rows)
    local known, names = {}, {}
    for _, profile in ipairs(state.cmake_profiles()) do
        local ctx = cmake.resolve_profile(profile)
        known[#known + 1] = ctx
        names[profile.name] = ctx
    end
    for _, row in ipairs(rows) do
        local ctx = cmake.resolve_profile(row.profile)
        row.context = ctx
        local name = row.profile.name
        row.status, row.errors = "Create", {}
        local status, errors = profiles.inspect(ctx)
        local existing = names[name]
        if not name or vim.trim(name) == "" or not row.profile.build_dir or vim.trim(row.profile.build_dir) == "" then
            row.status, row.errors = "Conflict", { "Profile name and build directory are required" }
        elseif status == "Conflict" or status == "Unavailable" then
            row.status, row.errors = status, errors
        elseif existing then
            if
                profiles.canonical(existing.binary_dir) == profiles.canonical(ctx.binary_dir)
                and compatible(existing, ctx)
                and vim.deep_equal(existing.profile, ctx.profile)
            then
                row.status = "Existing"
            else
                row.status, row.errors = "Conflict", { "Profile name already exists: " .. name }
            end
        else
            for _, other in ipairs(known) do
                if
                    profiles.canonical(other.binary_dir) == profiles.canonical(ctx.binary_dir)
                    and not compatible(other, ctx)
                then
                    row.status, row.errors =
                        "Conflict", { "Build directory is shared with incompatible profile " .. other.profile.name }
                    break
                end
            end
        end
        if row.selected and row.status == "Create" then
            known[#known + 1] = ctx
            names[name] = ctx
        end
    end
    return rows
end

local function transaction(change)
    local snapshot = vim.deepcopy(state.cmake())
    local ok, err = pcall(change)
    if ok then
        ok, err = state.save_cmake()
    end
    if not ok then
        state.get().cmake = snapshot
        state.set_active_cmake_profile(snapshot.active)
        return false, tostring(err)
    end
    return true
end

function M.apply(rows)
    if profiles.busy() then
        return false, "Finish the current operation before editing profiles"
    end
    M.validate(rows)
    local pending = {}
    for _, row in ipairs(rows) do
        if row.selected then
            if row.status == "Create" then
                pending[#pending + 1] = row.profile
            elseif row.status ~= "Existing" then
                return false, table.concat(row.errors, "\n")
            end
        end
    end
    return transaction(function()
        for _, profile in ipairs(pending) do
            state.add_cmake_profile(vim.deepcopy(profile))
        end
    end)
end

function M.import(source)
    if profiles.busy() then
        return nil, "Finish the current operation before editing profiles"
    end
    local added
    local ok, err = transaction(function()
        added = state.sync_cmake_profiles(source)
    end)
    if not ok then
        return nil, err
    end
    return added
end

function M.clone(name)
    local profile = vim.deepcopy(assert(state.cmake_profile(name), "Unknown profile"))
    local base = name .. " copy"
    profile.name = base
    local index = 2
    while state.cmake_profile(profile.name) do
        profile.name = base .. " " .. index
        index = index + 1
    end
    local ctx = cmake.resolve_profile(name)
    profile.build_dir = profile.configure_preset and ctx.binary_dir or (ctx.binary_dir .. "-" .. slug(profile.name))
    return M.validate({ { profile = profile, selected = true } })
end

function M.remove(name, replacement)
    if profiles.busy() then
        return false, "Finish the current operation before editing profiles"
    end
    if not state.cmake_profile(name) then
        return false, "Unknown profile"
    end
    local active = state.active_cmake_profile() == name
    if active and #state.cmake_profiles() > 1 then
        if not replacement or replacement == name or not state.cmake_profile(replacement) then
            return false, "Choose another active profile"
        end
        local status, errors = profiles.inspect(cmake.resolve_profile(replacement))
        if status == "Conflict" or status == "Unavailable" then
            return false, table.concat(errors, "\n")
        end
    end
    local ok, err = transaction(function()
        state.remove_cmake_profile(name)
        if active then
            state.set_active_cmake_profile(replacement)
        end
    end)
    if ok and active then
        cmake.refresh_targets()
        vim.api.nvim_exec_autocmds("User", { pattern = "OrchLaunchCMakeSynced", modeline = false })
        vim.api.nvim_exec_autocmds("User", { pattern = "OrchLaunchProfileChanged", modeline = false })
    end
    return ok, err
end

return M
