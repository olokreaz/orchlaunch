-- OrchLaunch — the vcpkg manifest screen.
--
-- A nui.nvim menu (through `orchlaunch.ui.menu`, which falls back to the
-- keyboard picker when nui is absent) for the project's `vcpkg.json`:
--
--   Dependencies (N)      list ports; edit features / remove them
--   Add dependency…       port, optional `version>=` constraint, features
--   Manifest fields…      name, version*, builtin-baseline, description
--   Configure CMake       runs configure, which installs the manifest
--   Open vcpkg.json       edit the raw file
--
-- Every change is written immediately (atomically, through `config.save`), so
-- the CMake toolchain sees it on the next configure. Screens re-read the
-- manifest after each save and come back to the level they were opened from;
-- `<Esc>` walks back one level, `q` closes.

local menu = require("orchlaunch.ui.menu")
local vcpkg = require("orchlaunch.vcpkg")

local M = {}

local INFO = menu.levels.info
local WARN = menu.levels.warn
local ERROR = menu.levels.error

local ADD = "a"
local DELETE = "d"
local OPEN = "o"
local CONFIGURE = "x"

---@param manifest OrchVcpkgManifest
---@return string
local function manifest_label(manifest)
    local short = vim.fn.fnamemodify(manifest.path, ":~:.")
    return short ~= "" and short or manifest.path
end

--- Persists the manifest; the caller decides whether to continue on failure.
---@param manifest OrchVcpkgManifest
---@return boolean ok
local function save(manifest)
    local ok, err = vcpkg.save(manifest)
    if not ok then
        menu.notify(("cannot write %s: %s"):format(manifest.path, tostring(err)), ERROR)
        return false
    end
    menu.notify(
        ("saved %s — %d dependencies"):format(manifest_label(manifest), #vcpkg.dependencies(manifest)),
        INFO
    )
    return true
end

---@param manifest OrchVcpkgManifest
local function open_raw(manifest)
    vim.cmd("edit " .. vim.fn.fnameescape(manifest.path))
end

--- Configure, which is where the vcpkg toolchain installs the manifest.
local function configure()
    local ok, runner = pcall(require, "orchlaunch.runner")
    if not ok or type(runner) ~= "table" or type(runner.configure_async) ~= "function" then
        menu.notify("cannot run configure: the runner is unavailable", ERROR)
        return
    end
    menu.notify("configuring — vcpkg installs the manifest here", INFO)
    runner.configure_async()
end

---@param dependency OrchVcpkgDependency
---@return string
local function dependency_hint(dependency)
    local parts = {}
    if #dependency.features > 0 then
        parts[#parts + 1] = "features: " .. table.concat(dependency.features, ", ")
    end
    if dependency.version then
        parts[#parts + 1] = "version>= " .. dependency.version
    end
    if dependency.default_features == false then
        parts[#parts + 1] = "default-features: false"
    end
    if dependency.platform then
        parts[#parts + 1] = dependency.platform
    end
    if dependency.host then
        parts[#parts + 1] = "host"
    end
    return table.concat(parts, " · ")
end

---@param text? string
---@return string?
local function non_empty(text)
    text = vim.trim(text or "")
    return text ~= "" and text or nil
end

-- ============================================================================
-- Screens (mutually recursive: each one can come back to another)
-- ============================================================================

local open_main, open_dependencies, open_dependency, open_fields

--- Asks for a port name, its version constraint and its features, one prompt at
--- a time, then appends the dependency.
---@param manifest OrchVcpkgManifest
local function add_dependency(manifest)
    menu.input({
        title = "vcpkg — add dependency",
        prompt = "port name",
    }, function(name)
        name = non_empty(menu.parse_list(name)[1])
        if not name then
            open_main(manifest)
            return
        end

        menu.input({
            title = "vcpkg — " .. name,
            prompt = "version>= constraint (empty: any)",
        }, function(version)
            menu.input({
                title = "vcpkg — " .. name,
                prompt = "features (comma separated, empty: none)",
            }, function(features)
                local entry, err = vcpkg.add_dependency(manifest, name, {
                    version = non_empty(version),
                    features = menu.parse_list(features),
                })
                if not entry then
                    menu.notify(tostring(err), WARN)
                    open_dependencies(manifest)
                    return
                end
                save(manifest)
                open_dependencies(manifest)
            end)
        end)
    end)
end

---@param manifest OrchVcpkgManifest
---@param dependency? OrchVcpkgDependency
local function remove_dependency(manifest, dependency)
    if not dependency then
        return
    end
    if vcpkg.remove_dependency(manifest, dependency.name) then
        save(manifest)
        menu.notify("removed " .. dependency.name, INFO)
    end
    open_dependencies(manifest)
end

--- Sets the feature list of one dependency.
---@param manifest OrchVcpkgManifest
---@param dependency OrchVcpkgDependency
---@param value string?
local function set_features(manifest, dependency, value)
    if value == nil then
        open_dependency(manifest, dependency)
        return
    end

    local features = menu.parse_list(value)
    local ok, err = vcpkg.set_features(manifest, dependency.name, features)
    if not ok then
        menu.notify(tostring(err), WARN)
        open_dependencies(manifest)
        return
    end
    save(manifest)
    open_dependencies(manifest)
end

open_dependency = function(manifest, dependency)
    local items = {
        { separator = true, label = dependency.name },
        {
            label = "Features…",
            hint = #dependency.features > 0 and table.concat(dependency.features, ", ") or "none",
            run = function()
                menu.input({
                    title = "vcpkg — " .. dependency.name,
                    prompt = "features (comma separated, empty: none)",
                    default = table.concat(dependency.features, ", "),
                }, function(value)
                    set_features(manifest, dependency, value)
                end)
            end,
        },
        {
            label = "Remove",
            run = function()
                remove_dependency(manifest, dependency)
            end,
        },
        {
            label = "Copy name",
            run = function()
                vim.fn.setreg([["+]], dependency.name)
                menu.notify("copied " .. dependency.name, INFO)
                open_dependency(manifest, dependency)
            end,
        },
    }

    if dependency.version or dependency.platform or dependency.host or dependency.default_features ~= nil then
        items[#items + 1] = {
            label = "Constraint",
            hint = dependency_hint(dependency),
            run = function()
                menu.notify("edit version/platform/host in vcpkg.json (o)", INFO)
                open_dependency(manifest, dependency)
            end,
        }
    end

    menu.open({
        title = ("vcpkg — %s"):format(dependency.name),
        items = items,
        footer = "d remove · o open vcpkg.json · <Esc> back",
        keymaps = {
            [DELETE] = function()
                remove_dependency(manifest, dependency)
            end,
            [OPEN] = function()
                open_raw(manifest)
            end,
        },
        on_close = function()
            open_dependencies(manifest)
        end,
    })
end

---@param manifest OrchVcpkgManifest
---@param field string
---@param label string
---@param prompt string
---@param default? string
---@param required? boolean
local function edit_field(manifest, field, label, prompt, default, required)
    menu.input({
        title = "vcpkg — " .. label,
        prompt = prompt,
        default = default,
    }, function(value)
        if value == nil then
            open_fields(manifest)
            return
        end

        value = vim.trim(value)
        if required and value == "" then
            menu.notify(label .. " cannot be empty", WARN)
            open_fields(manifest)
            return
        end

        vcpkg.set_field(manifest, field, value)
        save(manifest)
        open_fields(manifest)
    end)
end

--- Items of the "manifest fields" screen (pure data, so it is testable).
---@param manifest OrchVcpkgManifest
---@return OrchMenuItem[]
local function field_items(manifest)
    local version_field = vcpkg.version_field(manifest)
    local baseline = vcpkg.get_field(manifest, "builtin-baseline")
    local suggested = vcpkg.suggested_baseline()

    local items = {
        { separator = true, label = manifest_label(manifest) },
        {
            label = "name",
            hint = tostring(vcpkg.get_field(manifest, "name") or "—"),
            run = function()
                edit_field(manifest, "name", "name", "package name", vcpkg.get_field(manifest, "name"), true)
            end,
        },
        {
            label = version_field,
            hint = tostring(vcpkg.get_field(manifest, version_field) or "—"),
            run = function()
                edit_field(
                    manifest,
                    version_field,
                    version_field,
                    "version",
                    vcpkg.get_field(manifest, version_field),
                    true
                )
            end,
        },
        {
            label = "builtin-baseline",
            hint = baseline and baseline:sub(1, 12) or "—",
            run = function()
                edit_field(manifest, "builtin-baseline", "builtin-baseline", "vcpkg commit id", baseline)
            end,
        },
    }

    if suggested and suggested ~= baseline then
        items[#items + 1] = {
            label = "builtin-baseline ← VCPKG_ROOT",
            hint = suggested:sub(1, 12),
            run = function()
                vcpkg.set_field(manifest, "builtin-baseline", suggested)
                save(manifest)
                open_fields(manifest)
            end,
        }
    end

    if baseline then
        items[#items + 1] = {
            label = "Remove builtin-baseline",
            run = function()
                vcpkg.set_field(manifest, "builtin-baseline", nil)
                save(manifest)
                open_fields(manifest)
            end,
        }
    end

    items[#items + 1] = {
        label = "description",
        hint = vcpkg.get_field(manifest, "description") ~= nil and "set" or "—",
        run = function()
            edit_field(manifest, "description", "description", "description", vcpkg.get_field(manifest, "description"))
        end,
    }

    return items
end

open_fields = function(manifest)
    menu.open({
        title = "vcpkg — manifest fields",
        items = field_items(manifest),
        footer = "o open vcpkg.json · <Esc> back",
        keymaps = {
            [OPEN] = function()
                open_raw(manifest)
            end,
        },
        on_close = function()
            open_main(manifest)
        end,
    })
end

--- Items of the "dependencies" screen (pure data).
---@param manifest OrchVcpkgManifest
---@return OrchMenuItem[]
local function dependency_items(manifest)
    local dependencies = vcpkg.dependencies(manifest)
    local items = {
        { separator = true, label = ("dependencies (%d)"):format(#dependencies) },
    }

    for _, dependency in ipairs(dependencies) do
        items[#items + 1] = {
            label = dependency.name,
            hint = dependency_hint(dependency),
            dependency = dependency,
            run = function()
                open_dependency(manifest, dependency)
            end,
        }
    end

    if #dependencies == 0 then
        items[#items + 1] = { label = "(none yet)", hint = "press a to add a port" }
    end

    return items
end

open_dependencies = function(manifest)
    menu.open({
        title = "vcpkg — dependencies",
        items = dependency_items(manifest),
        footer = "<CR> edit · a add · d remove · o open · <Esc> back",
        keymaps = {
            [ADD] = function()
                add_dependency(manifest)
            end,
            [DELETE] = function(item)
                remove_dependency(manifest, item and item.dependency)
            end,
            [OPEN] = function()
                open_raw(manifest)
            end,
        },
        on_close = function()
            open_main(manifest)
        end,
    })
end

--- Items of the top-level manifest screen (pure data).
---@param manifest OrchVcpkgManifest
---@return OrchMenuItem[]
local function main_items(manifest)
    local dependencies = vcpkg.dependencies(manifest)
    local version_field = vcpkg.version_field(manifest)
    local version = vcpkg.get_field(manifest, version_field)
    local name = vcpkg.get_field(manifest, "name")
    local baseline = vcpkg.get_field(manifest, "builtin-baseline")

    local names = {}
    for _, dependency in ipairs(dependencies) do
        names[#names + 1] = dependency.name
    end

    local header = ("%s · %s %s%s"):format(
        manifest_label(manifest),
        name or "unnamed",
        version or "?",
        baseline and (" · baseline " .. baseline:sub(1, 12)) or " · no baseline"
    )

    local items = {
        { separator = true, label = header },
        {
            label = ("Dependencies (%d)"):format(#dependencies),
            hint = #names > 0 and table.concat(names, ", ") or "none",
            run = function()
                open_dependencies(manifest)
            end,
        },
        {
            label = "Add dependency…",
            run = function()
                add_dependency(manifest)
            end,
        },
        {
            label = "Manifest fields…",
            hint = "name, version, baseline",
            run = function()
                open_fields(manifest)
            end,
        },
        { separator = true, label = "build" },
        {
            label = "Configure CMake (vcpkg install)",
            run = function()
                configure()
            end,
        },
        {
            label = "Open vcpkg.json",
            run = function()
                open_raw(manifest)
            end,
        },
    }

    return items
end

open_main = function(manifest)
    menu.open({
        title = "vcpkg manifest",
        items = main_items(manifest),
        footer = "a add · o open · x configure · q close",
        keymaps = {
            [ADD] = function()
                add_dependency(manifest)
            end,
            [OPEN] = function()
                open_raw(manifest)
            end,
            [CONFIGURE] = function()
                configure()
            end,
        },
    })
end

--- The screens as pure item builders, for tests and for other callers that
--- want to reuse the same actions outside this menu.
M.screens = {
    main = main_items,
    dependencies = dependency_items,
    fields = field_items,
}

-- ============================================================================
-- Entry point
-- ============================================================================

--- Opens the manifest screen; offers to create `vcpkg.json` when it is missing.
---@return any? handle nui menu handle (nil with the picker fallback)
function M.open()
    local manifest, err = vcpkg.load()
    if not manifest then
        menu.notify(tostring(err), ERROR)
        return nil
    end

    if manifest.exists then
        if manifest.had_comments then
            menu.notify("vcpkg.json has comments; saving from the menu rewrites it without them", WARN)
        end
        open_main(manifest)
        return nil
    end

    local dir = vcpkg.dir()
    local suggested = vim.fs.basename(dir)
    return menu.open({
        title = "vcpkg manifest",
        items = {
            { separator = true, label = "no vcpkg.json in " .. vim.fn.fnamemodify(dir, ":~:.") },
            {
                label = "Create vcpkg manifest…",
                hint = vcpkg.FILE,
                run = function()
                    menu.input({
                        title = "vcpkg — new manifest",
                        prompt = "package name",
                        default = suggested,
                    }, function(name)
                        name = vim.trim(name or "")
                        if name == "" then
                            return
                        end
                        local created, create_err = vcpkg.create(dir, name)
                        if not created then
                            menu.notify(tostring(create_err), ERROR)
                            return
                        end
                        menu.notify("created " .. manifest_label(created), INFO)
                        open_main(created)
                    end)
                end,
            },
            {
                label = "Open " .. vim.fn.fnamemodify(dir, ":~:."),
                run = function()
                    vim.cmd("edit " .. vim.fn.fnameescape(dir))
                end,
            },
        },
        footer = "q close",
    })
end

return M
