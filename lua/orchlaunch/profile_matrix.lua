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
        local architecture = ctx.architecture or "Unknown"
        local generator = ctx.generator or "Auto"
        local configuration = ctx.configuration and ctx.configuration ~= "" and ctx.configuration or "Auto"
        local search = table
            .concat(
                {
                    profile.name,
                    ctx.source_dir,
                    toolchain,
                    compiler,
                    architecture,
                    generator,
                    configuration,
                    profile.configure_preset or "",
                    profile.build_preset or "",
                },
                " "
            )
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
            local status, errors = profiles.inspect(ctx)
            cell[#cell + 1] = {
                context = ctx,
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

return M
