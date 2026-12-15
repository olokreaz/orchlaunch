-- OrchLaunch — the vcpkg manifest screen.
--
-- A nui.nvim menu (through `orchlaunch.ui.menu`, which falls back to the
-- keyboard picker when nui is absent) for the project's `vcpkg.json`:
--
--   Dependencies (N)      list ports with their constraints + what they are
--   Add dependency…       search the catalogue by name OR description, then
--                         edit the port before it is added (features, version)
--   Overrides (N)         pin exact versions (vcpkg `overrides`)
--   Manifest fields…      name, version*, builtin-baseline, description
--   Configure CMake       runs configure, which installs the manifest
--   Open vcpkg.json       edit the raw file
--
-- Version management is per dependency and follows vcpkg's own levels: a
-- `version>=` constraint in the manifest entry, and an exact pin through
-- `overrides`. Both are picked from the local checkout's versions database
-- (`$VCPKG_ROOT/versions/<letter>-/<port>.json`), with a typed fallback when
-- the database has no entry for the port. Feature sets come from the port
-- manifest, so the picker lists the real features (and their descriptions)
-- instead of asking for a comma separated string.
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
local FIND = "/"
local FEATURES = "f"
local VERSIONS = "v"
local KEYS = "?"

--- Features picked in the add flow, before the dependency exists: the port
--- screen and its feature picker are re-opened, so the choice lives outside the
--- builders. Keyed by port name.
local staged_features = {}

--- Manifest the add flow is working on (the feature picker returns to it).
local staged_manifest = nil

local open_main, open_dependencies, open_dependency, open_fields, open_help
local open_overrides, open_port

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
        ("saved %s — %d dependencies, %d overrides"):format(
            manifest_label(manifest),
            #vcpkg.dependencies(manifest),
            #vcpkg.overrides(manifest)
        ),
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

---@param text? string
---@return string?
local function non_empty(text)
    text = vim.trim(text or "")
    return text ~= "" and text or nil
end

---@param text string
---@param width integer
---@return string
local function shorten(text, width)
    if #text <= width then
        return text
    end
    return text:sub(1, width - 1) .. "…"
end

--- Every screen here carries a one-line hint per entry, so the box is wider
--- than `menu.open`'s default: a 64-column popup truncates every description.
---@param opts OrchMenuOptions
---@return any? handle
local function open_screen(opts)
    opts.width = opts.width or 84
    return menu.open(opts)
end

-- ============================================================================
-- Hints
-- ============================================================================

--- What a dependency carries, in one line.
---@param dependency OrchVcpkgDependency
---@param extras? boolean append the port description (default true)
---@return string
local function dependency_hint(dependency, extras)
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

    if extras ~= false then
        local info = vcpkg.describe(dependency.name)
        if info and info.description ~= "" then
            parts[#parts + 1] = shorten(info.description, 44)
        end
    end

    return table.concat(parts, " · ")
end

--- Which version a dependency resolves to right now, as the screens say it.
---@param manifest OrchVcpkgManifest
---@param dependency OrchVcpkgDependency
---@return string?
local function resolved_version(manifest, dependency)
    local pinned = vcpkg.override_version(manifest, dependency.name)
    if pinned then
        return "pinned " .. pinned
    end
    if dependency.version then
        return ">= " .. dependency.version
    end
    local installed = vcpkg.installed_version(dependency.name)
    return installed and ("installed " .. installed) or nil
end

-- ============================================================================
-- Versions
-- ============================================================================

--- Versions of `name` as list items: a typed-value escape hatch first, then
--- every version the checkout's versions database knows, newest first (the
--- order vcpkg writes them in).
---@param name string
---@param current? string version currently in use (marked `current`)
---@return { label: string, hint: string, version?: string, port_version?: integer, custom?: boolean }[]
local function version_items(name, current)
    local items = {
        {
            label = "type a version by hand…",
            hint = "any string the port accepts, e.g. 1.2.11 or 2020-09-23",
            custom = true,
        },
    }

    for _, entry in ipairs(vcpkg.versions(name)) do
        local parts = { entry.scheme }
        if entry.port_version and entry.port_version > 0 then
            parts[#parts + 1] = ("port-version %d"):format(entry.port_version)
        end
        if entry.git_tree then
            parts[#parts + 1] = "git-tree " .. entry.git_tree:sub(1, 7)
        end
        if current and current == entry.version then
            parts[#parts + 1] = "current"
        end
        items[#items + 1] = {
            label = entry.label,
            hint = table.concat(parts, " · "),
            version = entry.version,
            port_version = entry.port_version,
        }
    end

    return items
end

--- Asks which version of `name` to use.
---@param name string
---@param opts { current?: string, on_choose: fun(choice: { version: string, port_version?: integer }), on_close?: fun() }
local function choose_version(name, opts)
    opts = opts or {}
    local items = version_items(name, opts.current)

    local function type_one()
        menu.input({
            title = "vcpkg — " .. name,
            prompt = "version",
            default = opts.current or "",
        }, function(value)
            value = non_empty(value)
            if not value then
                if opts.on_close then
                    opts.on_close()
                end
                return
            end
            opts.on_choose({ version = value })
        end)
    end

    if #items == 1 then
        menu.notify(
            ("no versions database entry for %s (VCPKG_ROOT/versions) — type the version"):format(name),
            INFO
        )
        type_one()
        return
    end

    local finder = require("orchlaunch.ui.finder")
    finder.open({
        title = ("vcpkg — versions of %s"):format(name),
        source = function(query)
            local needle = vim.trim(query:lower())
            local out = {}
            for _, item in ipairs(items) do
                if item.custom or needle == "" or item.label:lower():find(needle, 1, true) then
                    out[#out + 1] = item
                end
            end
            return out, #out
        end,
        format = function(item)
            return item.label, item.hint
        end,
        on_choice = function(item)
            if item.custom then
                type_one()
                return
            end
            opts.on_choose(item)
        end,
        on_close = opts.on_close,
    })
end

-- ============================================================================
-- Features
-- ============================================================================

--- The selected features of `name`, in the port's own order (undeclared ones
--- typed by hand come last, alphabetically).
---@param name string
---@param selected table<string, boolean>
---@return string[]
local function selected_list(name, selected)
    local out = {}
    local declared = {}

    local port = vcpkg.port(name)
    if port then
        for _, feature in ipairs(port.features) do
            declared[feature.name] = true
            if selected[feature.name] then
                out[#out + 1] = feature.name
            end
        end
    end

    local extra = {}
    for feature in pairs(selected) do
        if selected[feature] and not declared[feature] then
            extra[#extra + 1] = feature
        end
    end
    table.sort(extra)
    for _, feature in ipairs(extra) do
        out[#out + 1] = feature
    end

    return out
end

--- The feature set of a port as toggle items: `[x] ssl` + its description.
---
--- Pure: the toggles carry `feature`/`custom` markers and `open_feature_picker`
--- attaches the handlers, so a test can assert the list without a popup.
---@param name string
---@param selected? table<string, boolean>
---@return OrchMenuItem[]
local function feature_items(name, selected)
    selected = selected or {}
    local port = vcpkg.port(name)
    local features = port and port.features or {}
    local defaults = {}
    for _, feature in ipairs(port and port.default_features or {}) do
        defaults[feature] = true
    end

    local items = {
        {
            separator = true,
            label = ("%s — features (%d selected)"):format(name, #selected_list(name, selected)),
        },
    }

    for _, feature in ipairs(features) do
        local parts = {}
        if defaults[feature.name] then
            parts[#parts + 1] = "default"
        end
        if feature.description ~= "" then
            parts[#parts + 1] = shorten(feature.description, 60)
        end
        items[#items + 1] = {
            label = (selected[feature.name] and "[x] " or "[ ] ") .. feature.name,
            hint = table.concat(parts, " · "),
            feature = feature.name,
        }
    end

    if #features == 0 then
        items[#items + 1] = {
            label = "(this port declares no named features)",
            hint = "press c to type one anyway",
        }
    end

    items[#items + 1] = {
        label = "Custom feature…",
        hint = "a feature the port does not declare in its manifest",
        custom = true,
    }

    return items
end

--- Opens the feature picker for `name`, mutating `selected` in place.
---@param name string
---@param selected table<string, boolean>
---@param opts { on_change?: fun(features: string[]), on_close?: fun() }
local function open_feature_picker(name, selected, opts)
    opts = opts or {}

    local function commit()
        local features = selected_list(name, selected)
        if opts.on_change then
            opts.on_change(features)
        end
    end

    local function reopen()
        commit()
        open_feature_picker(name, selected, opts)
    end

    local items = feature_items(name, selected)
    for _, item in ipairs(items) do
        if item.feature then
            local feature = item.feature
            item.run = function()
                if selected[feature] then
                    selected[feature] = nil
                else
                    selected[feature] = true
                end
                reopen()
            end
        elseif item.custom then
            item.run = function()
                menu.input({
                    title = "vcpkg — " .. name,
                    prompt = "feature name",
                }, function(value)
                    value = non_empty(value)
                    if value then
                        selected[value] = true
                    end
                    reopen()
                end)
            end
        end
    end

    open_screen({
        title = ("vcpkg — %s features"):format(name),
        items = items,
        footer = "<CR> toggle · c custom · <Esc> back",
        on_close = opts.on_close,
    })
end

--- Features of an existing dependency, written straight into the manifest.
---@param manifest OrchVcpkgManifest
---@param dependency OrchVcpkgDependency
local function edit_features(manifest, dependency)
    local selected = {}
    for _, feature in ipairs(dependency.features) do
        selected[feature] = true
    end

    open_feature_picker(dependency.name, selected, {
        on_change = function(features)
            local ok, err = vcpkg.set_features(manifest, dependency.name, features)
            if not ok then
                menu.notify(tostring(err), WARN)
                return
            end
            save(manifest)
        end,
        on_close = function()
            open_dependency(manifest, dependency)
        end,
    })
end

-- ============================================================================
-- Adding a port
-- ============================================================================

---@param manifest OrchVcpkgManifest
---@param name string
---@param opts { version?: string, pin?: { version: string, port_version?: integer } }
local function add_dependency(manifest, name, opts)
    opts = opts or {}
    local features = staged_features[name] or {}

    local entry, err = vcpkg.add_dependency(manifest, name, {
        version = opts.version,
        features = features,
    })
    if not entry then
        menu.notify(tostring(err), WARN)
        open_dependencies(manifest)
        return
    end

    if opts.pin then
        vcpkg.set_override(manifest, name, opts.pin.version, opts.pin.port_version)
    end

    staged_features[name] = nil
    save(manifest)

    local info = vcpkg.describe(name)
    local version_note = ""
    if opts.pin then
        version_note = " pinned to " .. opts.pin.version
    elseif opts.version then
        version_note = " >= " .. opts.version
    end
    menu.notify(
        ("added %s%s%s"):format(
            name,
            version_note,
            info and info.description ~= "" and (" — " .. shorten(info.description, 50)) or ""
        ),
        INFO
    )
    open_dependencies(manifest)
end

--- Items of the "one port, before adding it" screen.
---@param manifest OrchVcpkgManifest
---@param name string
---@return OrchMenuItem[]
local function port_items(manifest, name)
    local port = vcpkg.port(name)
    local staged = staged_features[name]
    if port and #port.features > 0 and staged == nil then
        staged = {}
        staged_features[name] = staged
    end
    staged = staged or {}
    local count = #selected_list(name, staged)

    local header_parts = { name }
    if port and port.version then
        header_parts[#header_parts + 1] = port.version
    end
    if port and port.description ~= "" then
        header_parts[#header_parts + 1] = shorten(port.description, 70)
    end

    local items = {
        { separator = true, label = table.concat(header_parts, " · ") },
        {
            label = "Add " .. name,
            hint = count > 0 and ("with features: " .. table.concat(selected_list(name, staged), ", "))
                or "plain dependency",
            run = function()
                add_dependency(manifest, name, {})
            end,
        },
        {
            label = "Features…",
            hint = port and #port.features > 0
                    and (("%d of %d selected"):format(count, #port.features))
                or "this port declares no named features",
            run = function()
                open_feature_picker(name, staged, {
                    on_close = function()
                        open_port(manifest, name)
                    end,
                })
            end,
        },
        {
            label = "Add with version>=…",
            hint = "constrain to at least a version from the local versions database",
            run = function()
                choose_version(name, {
                    on_choose = function(choice)
                        add_dependency(manifest, name, { version = choice.version })
                    end,
                    on_close = function()
                        open_port(manifest, name)
                    end,
                })
            end,
        },
        {
            label = "Add pinned to an exact version…",
            hint = "writes an `overrides` entry, which vcpkg resolves exactly",
            run = function()
                choose_version(name, {
                    on_choose = function(choice)
                        add_dependency(manifest, name, { pin = choice })
                    end,
                    on_close = function()
                        open_port(manifest, name)
                    end,
                })
            end,
        },
    }

    if port and port.homepage then
        items[#items + 1] = {
            label = "Open homepage",
            hint = port.homepage,
            run = function()
                vim.ui.open(port.homepage)
                open_port(manifest, name)
            end,
        }
    end

    return items
end

open_port = function(manifest, name)
    staged_manifest = manifest
    open_screen({
        title = "vcpkg — " .. name,
        items = port_items(manifest, name),
        footer = "<CR> select · <Esc> back · q close",
        on_close = function()
            staged_features[name] = nil
            if staged_manifest == manifest then
                open_main(manifest)
            end
        end,
    })
end

-- ============================================================================
-- One dependency
-- ============================================================================

---@param manifest OrchVcpkgManifest
---@param dependency? OrchVcpkgDependency
local function remove_dependency(manifest, dependency)
    if not dependency then
        return
    end
    local unpinned = vcpkg.remove_override(manifest, dependency.name)
    if not vcpkg.remove_dependency(manifest, dependency.name) then
        open_dependencies(manifest)
        return
    end
    save(manifest)
    menu.notify(("removed %s%s"):format(dependency.name, unpinned and " and its version pin" or ""), INFO)
    open_dependencies(manifest)
end

--- Items of the "one dependency" screen.
---@param manifest OrchVcpkgManifest
---@param dependency OrchVcpkgDependency
---@return OrchMenuItem[]
local function dependency_items(manifest, dependency)
    local port = vcpkg.port(dependency.name)
    local pinned = vcpkg.override_version(manifest, dependency.name)
    local installed = vcpkg.installed_version(dependency.name)
    local available = port and #port.features or 0

    local header_parts = { dependency.name }
    if pinned then
        header_parts[#header_parts + 1] = "pinned " .. pinned
    elseif dependency.version then
        header_parts[#header_parts + 1] = "version>= " .. dependency.version
    end
    if installed then
        header_parts[#header_parts + 1] = "installed " .. installed
    end
    if port and port.description ~= "" then
        header_parts[#header_parts + 1] = shorten(port.description, 60)
    end

    local items = {
        { separator = true, label = table.concat(header_parts, " · ") },
        {
            label = "Features…",
            hint = #dependency.features > 0
                    and (("%d selected: %s"):format(#dependency.features, table.concat(dependency.features, ", ")))
                or (available > 0 and ("none selected · %d available"):format(available) or "none"),
            run = function()
                edit_features(manifest, dependency)
            end,
        },
        {
            label = "default-features",
            hint = dependency.default_features == false
                    and "false — the port's default features stay off"
                or "true — the port's default features are enabled",
            run = function()
                vcpkg.set_constraint(manifest, dependency.name, {
                    default_features = dependency.default_features == false and vcpkg.CLEAR or false,
                })
                save(manifest)
                open_dependency(manifest, dependency)
            end,
        },
        { separator = true, label = "version" },
        {
            label = "Version constraint (version>=)…",
            hint = dependency.version and (">= " .. dependency.version)
                or "any version the baseline resolves",
            run = function()
                choose_version(dependency.name, {
                    current = dependency.version,
                    on_choose = function(choice)
                        vcpkg.set_constraint(manifest, dependency.name, { version = choice.version })
                        save(manifest)
                        open_dependency(manifest, dependency)
                    end,
                    on_close = function()
                        open_dependency(manifest, dependency)
                    end,
                })
            end,
        },
        {
            label = "Pin exact version (override)…",
            hint = pinned and ("pinned to " .. pinned) or "none — vcpkg uses the baseline",
            run = function()
                choose_version(dependency.name, {
                    current = pinned,
                    on_choose = function(choice)
                        local _, err = vcpkg.set_override(manifest, dependency.name, choice.version, choice.port_version)
                        if err then
                            menu.notify(tostring(err), WARN)
                            open_dependency(manifest, dependency)
                            return
                        end
                        save(manifest)
                        menu.notify(("pinned %s to %s"):format(dependency.name, choice.version), INFO)
                        open_dependency(manifest, dependency)
                    end,
                    on_close = function()
                        open_dependency(manifest, dependency)
                    end,
                })
            end,
        },
    }

    if pinned then
        items[#items + 1] = {
            label = "Remove version pin",
            hint = "drops the `overrides` entry, back to the baseline",
            run = function()
                if vcpkg.remove_override(manifest, dependency.name) then
                    save(manifest)
                    menu.notify("unpinned " .. dependency.name, INFO)
                end
                open_dependency(manifest, dependency)
            end,
        }
    end

    if dependency.version then
        items[#items + 1] = {
            label = "Clear version constraint",
            hint = "drops `version>=`",
            run = function()
                vcpkg.set_constraint(manifest, dependency.name, { version = vcpkg.CLEAR })
                save(manifest)
                open_dependency(manifest, dependency)
            end,
        }
    end

    items[#items + 1] = { separator = true, label = "build" }
    items[#items + 1] = {
        label = "host",
        hint = dependency.host and "true — built for the host, not the target" or "false",
        run = function()
            vcpkg.set_constraint(manifest, dependency.name, {
                host = dependency.host and vcpkg.CLEAR or true,
            })
            save(manifest)
            open_dependency(manifest, dependency)
        end,
    }
    items[#items + 1] = {
        label = "platform…",
        hint = dependency.platform or "all platforms",
        run = function()
            menu.input({
                title = "vcpkg — " .. dependency.name,
                prompt = "platform expression (empty: all)",
                default = dependency.platform or "",
            }, function(value)
                value = non_empty(value)
                vcpkg.set_constraint(manifest, dependency.name, {
                    platform = value or vcpkg.CLEAR,
                })
                save(manifest)
                open_dependency(manifest, dependency)
            end)
        end,
    }

    items[#items + 1] = { separator = true, label = "actions" }
    items[#items + 1] = {
        label = "Remove",
        hint = "delete this dependency (and its pin) from vcpkg.json",
        run = function()
            remove_dependency(manifest, dependency)
        end,
    }
    items[#items + 1] = {
        label = "Copy name",
        run = function()
            vim.fn.setreg([[+]], dependency.name)
            menu.notify("copied " .. dependency.name, INFO)
            open_dependency(manifest, dependency)
        end,
    }

    return items
end

---@param manifest OrchVcpkgManifest
---@param dependency? OrchVcpkgDependency
local function set_version_constraint(manifest, dependency)
    if not dependency then
        menu.notify("put the cursor on a dependency first", INFO)
        return
    end
    choose_version(dependency.name, {
        current = dependency.version,
        on_choose = function(choice)
            vcpkg.set_constraint(manifest, dependency.name, { version = choice.version })
            save(manifest)
            open_dependency(manifest, dependency)
        end,
        on_close = function()
            open_dependencies(manifest)
        end,
    })
end

open_dependency = function(manifest, dependency)
    if not dependency then
        open_dependencies(manifest)
        return
    end

    open_screen({
        title = ("vcpkg — %s"):format(dependency.name),
        items = dependency_items(manifest, dependency),
        footer = "f features · v versions · d remove · o open · ? keys · <Esc> back",
        keymaps = {
            [DELETE] = function()
                remove_dependency(manifest, dependency)
            end,
            [OPEN] = function()
                open_raw(manifest)
            end,
            [FEATURES] = function()
                edit_features(manifest, dependency)
            end,
            [VERSIONS] = function()
                set_version_constraint(manifest, dependency)
            end,
            [KEYS] = function()
                open_help(manifest)
            end,
        },
        on_close = function()
            open_dependencies(manifest)
        end,
    })
end

-- ============================================================================
-- Overrides
-- ============================================================================

---@param manifest OrchVcpkgManifest
---@param name string
---@return OrchVcpkgDependency?
local function dependency_record(manifest, name)
    for _, dependency in ipairs(vcpkg.dependencies(manifest)) do
        if dependency.name == name then
            return dependency
        end
    end
    return nil
end

--- Items of the "overrides" screen (pure data).
---@param manifest OrchVcpkgManifest
---@return OrchMenuItem[]
local function override_items(manifest)
    local overrides = vcpkg.overrides(manifest)
    local items = {
        { separator = true, label = ("overrides (%d)"):format(#overrides) },
    }

    for _, override in ipairs(overrides) do
        local parts = { "pinned to " .. override.version }
        if override.port_version and override.port_version > 0 then
            parts[#parts + 1] = ("port-version %d"):format(override.port_version)
        end
        if dependency_record(manifest, override.name) == nil then
            parts[#parts + 1] = "not a dependency of this manifest"
        end
        items[#items + 1] = {
            label = override.name,
            hint = table.concat(parts, " · "),
            override = override,
            run = function()
                local record = dependency_record(manifest, override.name)
                if record then
                    open_dependency(manifest, record)
                    return
                end
                menu.input({
                    title = "vcpkg — " .. override.name,
                    prompt = "pinned version",
                    default = override.version,
                }, function(value)
                    value = non_empty(value)
                    if value then
                        vcpkg.set_override(manifest, override.name, value)
                        save(manifest)
                    end
                    open_overrides(manifest)
                end)
            end,
        }
    end

    if #overrides == 0 then
        items[#items + 1] = {
            label = "(none)",
            hint = "vcpkg resolves every port from the baseline",
        }
    end

    items[#items + 1] = { separator = true, label = "pin a version" }
    items[#items + 1] = {
        label = "Pin a dependency to an exact version…",
        hint = "pick a dependency, then a version — writes `overrides`",
        run = function()
            local dependencies = vcpkg.dependencies(manifest)
            if #dependencies == 0 then
                menu.notify("add a dependency first", INFO)
                open_overrides(manifest)
                return
            end

            local finder = require("orchlaunch.ui.finder")
            finder.open({
                title = "vcpkg — pin which dependency",
                source = function(query)
                    local needle = vim.trim(query:lower())
                    local out = {}
                    for _, dependency in ipairs(dependencies) do
                        local info = vcpkg.describe(dependency.name)
                        local description = info and info.description or ""
                        local _, matched = vcpkg.score(needle, dependency.name, description)
                        if needle == "" or matched > 0 then
                            out[#out + 1] = { dependency = dependency, description = description }
                        end
                    end
                    return out, #dependencies
                end,
                format = function(item)
                    return item.dependency.name, item.description
                end,
                on_choice = function(item)
                    choose_version(item.dependency.name, {
                        current = vcpkg.override_version(manifest, item.dependency.name),
                        on_choose = function(choice)
                            vcpkg.set_override(
                                manifest,
                                item.dependency.name,
                                choice.version,
                                choice.port_version
                            )
                            save(manifest)
                            open_overrides(manifest)
                        end,
                        on_close = function()
                            open_overrides(manifest)
                        end,
                    })
                end,
                on_close = function()
                    open_overrides(manifest)
                end,
            })
        end,
    }

    return items
end

open_overrides = function(manifest)
    open_screen({
        title = "vcpkg — overrides",
        items = override_items(manifest),
        footer = "d unpin · o open vcpkg.json · ? keys · <Esc> back",
        keymaps = {
            [DELETE] = function(item)
                local override = item and item.override
                if override and vcpkg.remove_override(manifest, override.name) then
                    save(manifest)
                    menu.notify("unpinned " .. override.name, INFO)
                end
                open_overrides(manifest)
            end,
            [OPEN] = function()
                open_raw(manifest)
            end,
            [KEYS] = function()
                open_help(manifest)
            end,
        },
        on_close = function()
            open_main(manifest)
        end,
    })
end

-- ============================================================================
-- Manifest fields
-- ============================================================================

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
    local overrides = #vcpkg.overrides(manifest)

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

    items[#items + 1] = { separator = true, label = "versions" }
    items[#items + 1] = {
        label = ("Overrides (%d)"):format(overrides),
        hint = overrides > 0 and "exact version pins — click to see or unpin" or "no exact version pins",
        run = function()
            open_overrides(manifest)
        end,
    }

    return items
end

open_fields = function(manifest)
    open_screen({
        title = "vcpkg — manifest fields",
        items = field_items(manifest),
        footer = "o open vcpkg.json · ? keys · <Esc> back",
        keymaps = {
            [OPEN] = function()
                open_raw(manifest)
            end,
            [KEYS] = function()
                open_help(manifest)
            end,
        },
        on_close = function()
            open_main(manifest)
        end,
    })
end

-- ============================================================================
-- Dependencies screen
-- ============================================================================

--- Items of the "dependencies" screen (pure data).
---@param manifest OrchVcpkgManifest
---@return OrchMenuItem[]
local function dependency_list_items(manifest)
    local dependencies = vcpkg.dependencies(manifest)
    local items = {
        { separator = true, label = ("dependencies (%d)"):format(#dependencies) },
    }

    for _, dependency in ipairs(dependencies) do
        local hint = dependency_hint(dependency)
        local version = resolved_version(manifest, dependency)
        if version then
            hint = "[" .. version .. "]" .. (hint ~= "" and (" · " .. hint) or "")
        end
        items[#items + 1] = {
            label = dependency.name,
            hint = hint,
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

--- Searches the manifest's own dependencies (names and descriptions).
---@param manifest OrchVcpkgManifest
local function find_dependency(manifest)
    local dependencies = vcpkg.dependencies(manifest)
    if #dependencies == 0 then
        menu.notify("no dependencies yet — `a` adds a port from the catalogue", INFO)
        open_dependencies(manifest)
        return
    end

    local finder = require("orchlaunch.ui.finder")
    finder.open({
        title = "vcpkg — find dependency",
        source = function(query)
            local needle = vim.trim(query:lower())
            local results = {}
            for _, dependency in ipairs(dependencies) do
                local info = vcpkg.describe(dependency.name)
                local description = info and info.description or ""
                local score, matched = vcpkg.score(needle, dependency.name, description)
                if needle == "" or matched > 0 then
                    results[#results + 1] = {
                        dependency = dependency,
                        description = description,
                        score = score,
                    }
                end
            end
            if needle ~= "" then
                table.sort(results, function(left, right)
                    if left.score ~= right.score then
                        return left.score > right.score
                    end
                    return left.dependency.name < right.dependency.name
                end)
            end
            return results, #dependencies
        end,
        format = function(item)
            return item.dependency.name, item.description
        end,
        on_choice = function(item)
            open_dependency(manifest, item.dependency)
        end,
        on_close = function()
            open_dependencies(manifest)
        end,
    })
end

--- Searches the port catalogue and opens the chosen port for editing/adding.
---@param manifest OrchVcpkgManifest
local function add_dependency_prompt(manifest)
    if vcpkg.root() == nil then
        menu.notify("VCPKG_ROOT/ports not found — type the port name instead", WARN)
        menu.input({
            title = "vcpkg — add dependency",
            prompt = "port name",
        }, function(name)
            name = non_empty(name)
            if not name then
                open_main(manifest)
                return
            end
            open_port(manifest, name)
        end)
        return
    end

    local existing = {}
    for _, dependency in ipairs(vcpkg.dependencies(manifest)) do
        existing[dependency.name] = true
    end

    -- Read the catalogue once here, so typing in the finder stays instant.
    local index, total = vcpkg.index()
    if total == 0 or next(index) == nil then
        menu.notify("the vcpkg catalogue is empty — add ports by hand", WARN)
        return
    end
    menu.notify(("catalogue: %d ports — search by name or description"):format(total), INFO)

    local finder = require("orchlaunch.ui.finder")
    finder.open({
        title = "vcpkg — add port",
        source = function(query)
            local results, matched = vcpkg.search(query)
            local items = {}
            for _, result in ipairs(results) do
                if not existing[result.name] then
                    items[#items + 1] = result
                end
            end
            return items, matched
        end,
        format = function(item)
            return item.name, item.description
        end,
        on_choice = function(item)
            open_port(manifest, item.name)
        end,
        on_close = function()
            open_main(manifest)
        end,
    })
end

open_dependencies = function(manifest)
    open_screen({
        title = "vcpkg — dependencies",
        items = dependency_list_items(manifest),
        footer = "<CR> edit · / find · a add · f features · v versions · d remove · ? keys",
        keymaps = {
            [ADD] = function()
                add_dependency_prompt(manifest)
            end,
            [DELETE] = function(item)
                remove_dependency(manifest, item and item.dependency)
            end,
            [OPEN] = function()
                open_raw(manifest)
            end,
            [FIND] = function()
                find_dependency(manifest)
            end,
            [FEATURES] = function(item)
                local dependency = item and item.dependency
                if dependency then
                    edit_features(manifest, dependency)
                else
                    menu.notify("put the cursor on a dependency first", INFO)
                end
            end,
            [VERSIONS] = function(item)
                set_version_constraint(manifest, item and item.dependency)
            end,
            [KEYS] = function()
                open_help(manifest)
            end,
        },
        on_close = function()
            open_main(manifest)
        end,
    })
end

-- ============================================================================
-- Keys
-- ============================================================================

--- The key list, with what each key does.
local KEY_HELP = {
    { "<CR>", "open the highlighted entry" },
    { "a", "add a port — searches the catalogue by name AND description" },
    { "/", "search the entries on this screen" },
    { "f", "pick the features of the highlighted dependency" },
    { "v", "pick a version for the highlighted dependency (versions database)" },
    { "d", "remove the highlighted dependency (or unpin an override)" },
    { "o", "open vcpkg.json as a buffer" },
    { "x", "configure CMake — the vcpkg toolchain installs the manifest" },
    { "?", "this list" },
    { "<Esc>", "back one level" },
    { "q", "close the menu" },
}

---@param manifest OrchVcpkgManifest
---@return OrchMenuItem[]
local function help_items(manifest)
    local items = { { separator = true, label = "keys" } }
    for _, entry in ipairs(KEY_HELP) do
        items[#items + 1] = { label = entry[1], hint = entry[2] }
    end
    items[#items + 1] = { separator = true, label = manifest_label(manifest) }
    items[#items + 1] = {
        label = "versioning",
        hint = "`version>=` constrains, `overrides` pins exactly, the baseline picks the rest",
    }
    return items
end

open_help = function(manifest)
    open_screen({
        title = "vcpkg — keys",
        items = help_items(manifest),
        footer = "<Esc> back",
        on_close = function()
            open_main(manifest)
        end,
    })
end

-- ============================================================================
-- Main screen
-- ============================================================================

--- Items of the top-level manifest screen (pure data).
---@param manifest OrchVcpkgManifest
---@return OrchMenuItem[]
local function main_items(manifest)
    local dependencies = vcpkg.dependencies(manifest)
    local overrides = vcpkg.overrides(manifest)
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
            hint = #names > 0 and shorten(table.concat(names, ", "), 60) or "none",
            run = function()
                open_dependencies(manifest)
            end,
        },
        {
            label = "Add dependency…",
            hint = "search the vcpkg catalogue: name and description",
            run = function()
                add_dependency_prompt(manifest)
            end,
        },
        {
            label = "Find dependency…",
            hint = "filter the ports already in the manifest",
            run = function()
                find_dependency(manifest)
            end,
        },
        {
            label = ("Overrides (%d)"):format(#overrides),
            hint = #overrides > 0 and "exact version pins" or "no exact version pins",
            run = function()
                open_overrides(manifest)
            end,
        },
        {
            label = "Manifest fields…",
            hint = "name, version, builtin-baseline, description",
            run = function()
                open_fields(manifest)
            end,
        },
        { separator = true, label = "build" },
        {
            label = "Configure CMake (vcpkg install)",
            hint = "the toolchain installs the manifest; output in the CMake window",
            run = function()
                configure()
            end,
        },
        {
            label = "Open vcpkg.json",
            hint = vim.fs.basename(manifest.path),
            run = function()
                open_raw(manifest)
            end,
        },
        {
            label = "Keys & help",
            hint = "what every key does",
            run = function()
                open_help(manifest)
            end,
        },
    }

    return items
end

open_main = function(manifest)
    staged_manifest = nil
    open_screen({
        title = "vcpkg manifest",
        items = main_items(manifest),
        footer = "<CR> select · a add · / find · o open · x configure · ? keys · q close",
        keymaps = {
            [ADD] = function()
                add_dependency_prompt(manifest)
            end,
            [FIND] = function()
                find_dependency(manifest)
            end,
            [OPEN] = function()
                open_raw(manifest)
            end,
            [CONFIGURE] = function()
                configure()
            end,
            [KEYS] = function()
                open_help(manifest)
            end,
        },
    })
end

--- The screens as pure item builders, for tests and for other callers that
--- want to reuse the same actions outside this menu.
M.screens = {
    main = main_items,
    dependencies = dependency_list_items,
    dependency = dependency_items,
    port = port_items,
    features = feature_items,
    versions = version_items,
    overrides = override_items,
    fields = field_items,
    help = help_items,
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
    return open_screen({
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
