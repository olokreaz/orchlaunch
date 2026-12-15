-- OrchLaunch vcpkg workspace. The finder presents the catalogue and manifest
-- dependencies, with action menus for package drafts and project operations.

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

local open_main, open_dependencies, open_dependency, open_fields, open_help
local open_overrides, open_port, dependency_record, browse_catalogue, open_project_actions

---@param manifest OrchVcpkgManifest
---@return string
local function manifest_label(manifest)
    local short = vim.fn.fnamemodify(manifest.path, ":~:.")
    return short ~= "" and short or manifest.path
end

local function profile_state()
    local state = require("orchlaunch.state")
    if state.is_loaded() then
        return state
    end
end

local function can_switch_profile()
    local state = profile_state()
    return state and #state.cmake_profiles() > 1
end

local function switch_profile(back)
    local state = profile_state()
    require("orchlaunch.select").select_cmake_profile({
        prompt = "Choose CMake profile for vcpkg",
        on_cancel = back,
        on_select = function(profile)
            local previous = state.active_cmake_profile()
            if profile.name == previous then
                return back()
            end
            state.set_active_cmake_profile(profile.name)
            if not state.save() then
                state.set_active_cmake_profile(previous)
                return back()
            end
            M.open()
        end,
    })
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

--- Save a manifest edit and any required initial baseline together.
local function save_edit(manifest, edit, versioned)
    local draft = vim.deepcopy(manifest)
    if versioned then
        local ok, err = vcpkg.ensure_baseline(draft)
        if not ok then
            menu.notify(err, WARN)
            return false
        end
    end
    local ok, err = edit(draft)
    if not ok then
        menu.notify(err, WARN)
        return false
    end
    if not save(draft) then
        return false
    end
    manifest.data = draft.data
    manifest.exists = draft.exists
    return true
end

local function set_version(manifest, name, choice, pin)
    return save_edit(manifest, function(draft)
        if pin then
            return vcpkg.set_override(draft, name, choice.version, choice.port_version)
        end
        vcpkg.remove_override(draft, name)
        return vcpkg.set_constraint(draft, name, { version = choice.label })
    end, true)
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
    runner.configure_async(vcpkg.reset_installed)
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
    -- Treat shortcuts like Enter, which unmounts the current nui menu first.
    for key, action in pairs(opts.keymaps or {}) do
        opts.keymaps[key] = function(item, popup)
            popup:unmount()
            action(item)
        end
    end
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
    local pinned = vcpkg.override_label(manifest, dependency.name)
    if pinned then
        return "pinned " .. pinned
    end
    if dependency.version then
        return ">= " .. dependency.version
    end
    local installed = vcpkg.installed_version(dependency.name, true)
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

    local installed = vcpkg.installed_version(name, true)
    for _, entry in ipairs(vcpkg.versions(name)) do
        local parts = { entry.scheme }
        if installed == entry.label then
            parts[#parts + 1] = "installed"
        end
        if current == entry.label then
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
---@param opts { current?: string, mode?: string, on_choose: fun(choice: { label: string, version: string, port_version?: integer }), on_close?: fun() }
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
            local version, revision = value:match("^(.+)#(%d+)$")
            opts.on_choose({ version = version or value, port_version = tonumber(revision), label = value })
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
    local initial_index = 1
    for index = 2, #items do
        if items[index].label == opts.current then
            initial_index = index - 1
            break
        end
    end
    finder.open({
        title = ("vcpkg — %s · %s"):format(name, opts.mode or "versions"),
        initial_index = initial_index,
        source = function(query)
            local needle = vim.trim(query:lower())
            local out = {}
            for index = 2, #items do
                local item = items[index]
                if needle == "" or item.label:lower():find(needle, 1, true) then
                    out[#out + 1] = item
                end
            end
            out[#out + 1] = items[1]
            return out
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
local function edit_features(manifest, dependency, back)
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
            open_dependency(manifest, dependency, back)
        end,
    })
end

-- ============================================================================
-- Adding a port
-- ============================================================================

--- Items for an uncommitted dependency. The same draft is used when returning
--- from feature and version pickers.
local function port_items(manifest, name, back, draft)
    draft = draft or { features = {} }
    local port = vcpkg.port(name)
    local info = draft.info or port or {}
    local function reopen()
        open_port(manifest, name, back, draft)
    end
    local function stage_version(pin)
        choose_version(name, {
            current = draft.choice and draft.choice.label or nil,
            mode = pin and "exact pin" or "minimum version",
            on_choose = function(choice)
                draft.choice = choice
                draft.pin = pin
                reopen()
            end,
            on_close = reopen,
        })
    end
    local function add()
        local choice = draft.choice
        local saved = save_edit(manifest, function(updated)
            local entry, err = vcpkg.add_dependency(updated, name, {
                version = choice and not draft.pin and choice.label or nil,
                features = selected_list(name, draft.features),
                default_features = draft.default_features,
            })
            if not entry then
                return false, err
            end
            if choice and draft.pin then
                return vcpkg.set_override(updated, name, choice.version, choice.port_version)
            end
            return true
        end, choice ~= nil)
        if saved then
            if back then
                back()
            else
                open_dependencies(manifest)
            end
        else
            reopen()
        end
    end

    local features = selected_list(name, draft.features)
    local version = draft.choice and ((draft.pin and "exact " or "minimum ") .. draft.choice.label)
        or "registry default"
    local function edit_draft_features()
        open_feature_picker(name, draft.features, { on_close = reopen })
    end
    local versions = {
        {
            label = "Minimum version…",
            hint = "set version>=",
            run = function()
                stage_version(false)
            end,
        },
        {
            label = "Exact version…",
            hint = "pin through overrides",
            run = function()
                stage_version(true)
            end,
        },
    }
    if draft.choice then
        versions[#versions + 1] = {
            label = "Use registry default",
            hint = "clear " .. version,
            run = function()
                draft.choice = nil
                reopen()
            end,
        }
    end
    local function edit_draft_version()
        open_screen({
            title = "vcpkg — " .. name .. " · Version",
            items = versions,
            footer = "<CR> select · <Esc> back",
            on_close = reopen,
        })
    end

    local items = {
        { separator = true, label = info.version and (name .. " · " .. info.version) or name },
    }
    if info.description and info.description ~= "" then
        items[#items + 1] = { separator = true, label = info.description }
    end
    vim.list_extend(items, {
        {
            label = "Features…",
            hint = #features > 0 and table.concat(features, ", ") or "choose optional features",
            run = edit_draft_features,
        },
        {
            label = "Default features",
            hint = draft.default_features == false and "disabled" or "enabled",
            run = function()
                if draft.default_features == false then
                    draft.default_features = nil
                else
                    draft.default_features = false
                end
                reopen()
            end,
        },
        {
            label = "Version…",
            hint = version,
            run = edit_draft_version,
        },
    })
    if port and port.homepage then
        items[#items + 1] = {
            label = "Open homepage",
            hint = port.homepage,
            run = function()
                vim.ui.open(port.homepage)
                reopen()
            end,
        }
    end
    items[#items + 1] = {
        label = "Add " .. name,
        hint = version,
        run = add,
    }
    return items, {
        [ADD] = add,
        [FEATURES] = edit_draft_features,
        [VERSIONS] = edit_draft_version,
    }
end

open_port = function(manifest, name, back, draft)
    local items, keymaps = port_items(manifest, name, back, draft)
    open_screen({
        title = "vcpkg — Add " .. name,
        items = items,
        footer = "f features · v version · a add · <Esc> back",
        keymaps = keymaps,
        on_close = back or function()
            open_main(manifest)
        end,
    })
end

-- ============================================================================
-- One dependency
-- ============================================================================

---@param manifest OrchVcpkgManifest
---@param dependency? OrchVcpkgDependency
local function remove_dependency(manifest, dependency, back)
    if not dependency then
        open_dependencies(manifest)
        return
    end
    save_edit(manifest, function(draft)
        if not vcpkg.remove_dependency(draft, dependency.name) then
            return false, dependency.name .. " is absent from the manifest"
        end
        vcpkg.remove_override(draft, dependency.name)
        return true
    end)
    if back then
        back()
    else
        open_dependencies(manifest)
    end
end

local function dependency_version_items(manifest, dependency, reopen)
    local pinned = vcpkg.override_label(manifest, dependency.name)
    local items = {
        {
            label = "Version constraint (version>=)…",
            hint = dependency.version and (">= " .. dependency.version)
                or (pinned and "replaces the exact pin" or "any version the baseline resolves"),
            run = function()
                choose_version(dependency.name, {
                    current = dependency.version,
                    mode = "minimum version",
                    on_choose = function(choice)
                        set_version(manifest, dependency.name, choice, false)
                        reopen()
                    end,
                    on_close = function()
                        reopen()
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
                    mode = "exact pin",
                    on_choose = function(choice)
                        set_version(manifest, dependency.name, choice, true)
                        reopen()
                    end,
                    on_close = function()
                        reopen()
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
                save_edit(manifest, function(draft)
                    return vcpkg.remove_override(draft, dependency.name)
                end)
                reopen()
            end,
        }
    end

    if dependency.version then
        items[#items + 1] = {
            label = "Clear version constraint",
            hint = "drops `version>=`",
            run = function()
                save_edit(manifest, function(draft)
                    return vcpkg.set_constraint(draft, dependency.name, { version = vcpkg.CLEAR })
                end)
                reopen()
            end,
        }
    end

    return items
end

--- Items of the "one dependency" screen.
---@param manifest OrchVcpkgManifest
---@param dependency OrchVcpkgDependency
---@return OrchMenuItem[]
local function dependency_items(manifest, dependency, back)
    local port = vcpkg.port(dependency.name)
    local pinned = vcpkg.override_label(manifest, dependency.name)
    local installed = vcpkg.installed_version(dependency.name, true)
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
                edit_features(manifest, dependency, back)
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
                open_dependency(manifest, dependency, back)
            end,
        },
        { separator = true, label = "version" },
    }
    vim.list_extend(items, dependency_version_items(manifest, dependency, function()
        open_dependency(manifest, dependency, back)
    end))

    items[#items + 1] = { separator = true, label = "build" }
    items[#items + 1] = {
        label = "host",
        hint = dependency.host and "true — built for the host, not the target" or "false",
        run = function()
            vcpkg.set_constraint(manifest, dependency.name, {
                host = dependency.host and vcpkg.CLEAR or true,
            })
            save(manifest)
            open_dependency(manifest, dependency, back)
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
                if value == nil then
                    open_dependency(manifest, dependency, back)
                    return
                end
                value = non_empty(value)
                vcpkg.set_constraint(manifest, dependency.name, {
                    platform = value or vcpkg.CLEAR,
                })
                save(manifest)
                open_dependency(manifest, dependency, back)
            end)
        end,
    }

    items[#items + 1] = { separator = true, label = "actions" }
    items[#items + 1] = {
        label = "Remove",
        hint = "delete this dependency (and its pin) from vcpkg.json",
        run = function()
            remove_dependency(manifest, dependency, back)
        end,
    }
    items[#items + 1] = {
        label = "Copy name",
        run = function()
            vim.fn.setreg([[+]], dependency.name)
            menu.notify("copied " .. dependency.name, INFO)
            open_dependency(manifest, dependency, back)
        end,
    }

    return items
end

---@param manifest OrchVcpkgManifest
---@param dependency? OrchVcpkgDependency
local function open_version_settings(manifest, dependency, back)
    if not dependency then
        menu.notify("put the cursor on a dependency first", INFO)
        return
    end
    local function reopen()
        open_dependency(manifest, dependency, back)
    end
    open_screen({
        title = "vcpkg — " .. dependency.name .. " · version settings",
        items = dependency_version_items(manifest, dependency, reopen),
        footer = "<CR> select · <Esc> back",
        on_close = reopen,
    })
end

open_dependency = function(manifest, dependency, back)
    dependency = dependency and dependency_record(manifest, dependency.name)
    if not dependency then
        open_dependencies(manifest)
        return
    end

    open_screen({
        title = ("vcpkg — %s"):format(dependency.name),
        items = dependency_items(manifest, dependency, back),
        footer = "f features · v versions · d remove · o open · ? keys · <Esc> back",
        keymaps = {
            [DELETE] = function()
                remove_dependency(manifest, dependency, back)
            end,
            [OPEN] = function()
                open_raw(manifest)
            end,
            [FEATURES] = function()
                edit_features(manifest, dependency, back)
            end,
            [VERSIONS] = function()
                open_version_settings(manifest, dependency, back)
            end,
            [KEYS] = function()
                open_help(manifest)
            end,
        },
        on_close = back or function()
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
dependency_record = function(manifest, name)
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
                choose_version(override.name, {
                    current = vcpkg.override_label(manifest, override.name),
                    mode = "exact pin",
                    on_choose = function(choice)
                        set_version(manifest, override.name, choice, true)
                        open_overrides(manifest)
                    end,
                    on_close = function()
                        open_overrides(manifest)
                    end,
                })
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
                        current = vcpkg.override_label(manifest, item.dependency.name),
                        mode = "exact pin",
                        on_choose = function(choice)
                            set_version(manifest, item.dependency.name, choice, true)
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

--- One workspace for the registry catalogue and the manifest's dependencies.
browse_catalogue = function(manifest, back, query, initial_index, view)
    view = view or { scope = "all", marked = {} }
    local index, handle
    local existing, added_index, all_index = {}, {}, {}
    local added_count, catalogue_count = 0, 0
    local installed = vcpkg.installed(true)
    local state = profile_state()
    local profile = state and state.active_cmake_profile()
    local switchable = can_switch_profile()

    local function reopen(needle, position)
        return function()
            browse_catalogue(manifest, back, needle, position, view)
        end
    end

    local function sync_dependencies()
        existing, added_index = {}, {}
        added_count = 0
        all_index = index and vim.tbl_extend("force", {}, index) or {}
        for _, dependency in ipairs(vcpkg.dependencies(manifest)) do
            local name = dependency.name
            existing[name] = dependency
            added_count = added_count + 1
            added_index[name] = all_index[name] or vcpkg.describe(name) or { description = "" }
            all_index[name] = added_index[name]
        end
        catalogue_count = vim.tbl_count(all_index)
    end

    local function refresh()
        if handle then
            handle.refresh()
        end
    end

    local function load(force)
        if not index then
            sync_dependencies()
        end
        vcpkg.load_search_index(vim.fs.dirname(manifest.path), function(loaded)
            index = loaded
            sync_dependencies()
            refresh()
        end, force)
    end

    local function manual_port(default, return_to_results)
        menu.input({
            title = "vcpkg — Add a port by name",
            prompt = "port name",
            default = default or "",
        }, function(name)
            name = non_empty(name)
            if not name or not name:match("^[a-z0-9][a-z0-9%-]*$") then
                if name then
                    menu.notify("use a vcpkg port name such as curl or boost-filesystem", WARN)
                end
                return_to_results()
                return
            end
            if existing[name] then
                open_dependency(manifest, existing[name], return_to_results)
            else
                open_port(manifest, name, return_to_results)
            end
        end)
    end

    local function batch(item, removing)
        local marked = vim.tbl_keys(view.marked)
        if #marked == 0 and item and not item.manual then
            marked[1] = item.name
        end
        local ports = vim.tbl_filter(function(name)
            return (existing[name] ~= nil) == removing
        end, marked)
        if #ports == 0 then
            menu.notify(removing and "Select a manifest dependency to remove" or "Select a package to add", INFO)
            return
        end

        table.sort(ports)
        if save_edit(manifest, function(draft)
            for _, name in ipairs(ports) do
                if removing then
                    vcpkg.remove_dependency(draft, name)
                    vcpkg.remove_override(draft, name)
                else
                    local entry, err = vcpkg.add_dependency(draft, name)
                    if not entry then
                        return false, err
                    end
                end
            end
            return true
        end) then
            for _, name in ipairs(ports) do
                view.marked[name] = nil
            end
            sync_dependencies()
            refresh()
            menu.notify(("%s %d package(s) %s the manifest"):format(
                removing and "Removed" or "Added", #ports, removing and "from" or "to"
            ), INFO)
        end
    end

    load(false)
    local finder = require("orchlaunch.ui.finder")
    handle = finder.open({
        title = "vcpkg packages",
        status = function()
            local all = index and tostring(catalogue_count) or "…"
            local added = ("Added %d"):format(added_count)
            all = "All " .. all
            local scope = view.scope == "added" and ("[" .. added .. "]  " .. all)
                or (added .. "  [" .. all .. "]")
            local marked = vim.tbl_count(view.marked)
            local title = profile and ("vcpkg · " .. profile) or "vcpkg"
            return title .. " · " .. scope .. (marked > 0 and (" · %d marked"):format(marked) or "")
        end,
        empty = function()
            if view.scope == "all" and not index then
                return "Loading vcpkg catalogue…"
            end
            return view.scope == "added" and "No matching manifest dependencies · Tab for all packages"
                or "No matching packages"
        end,
        on_refresh = function()
            vcpkg.reset_installed()
            installed = vcpkg.installed(true)
            load(true)
        end,
        query = query,
        initial_index = initial_index,
        side_preview = true,
        footer = {
            "Manifest " .. manifest_label(manifest),
            "Enter details · Tab Added/All · ^T mark · ^A add · ^D remove",
            (switchable and "F6 profile · " or "") .. "^O project actions · ^R reload · Esc close",
        },
        actions = {
            ["<F6>"] = switchable and function(_, needle, position, close)
                close()
                switch_profile(reopen(needle, position))
            end or nil,
            ["<Tab>"] = function()
                view.scope = view.scope == "added" and "all" or "added"
                refresh()
            end,
            ["<C-t>"] = function(item)
                if item and not item.manual then
                    view.marked[item.name] = not view.marked[item.name] or nil
                    refresh()
                end
            end,
            ["<C-a>"] = function(item)
                batch(item, false)
            end,
            ["<C-d>"] = function(item)
                batch(item, true)
            end,
            ["<C-o>"] = function(_, needle, position, close)
                close()
                local return_to_results = reopen(needle, position)
                open_project_actions(manifest, return_to_results, function()
                    manual_port(nil, return_to_results)
                end)
            end,
        },
        source = function(needle)
            if view.scope == "added" then
                return vcpkg.search(needle, math.huge, added_index)
            end
            if not index then
                return {}
            end
            local results = vcpkg.search(needle, math.huge, all_index)
            if #results == 0 then
                local hint = next(index) == nil and "Catalogue unavailable · check VCPKG_ROOT"
                    or "Enter a port absent from the catalogue"
                return { { name = "Enter port name…", description = hint, manual = true } }
            end
            return results
        end,
        format = function(item)
            if item.manual then
                return item.name, ""
            end
            local mark = view.marked[item.name] and "● " or "  "
            local detail = item.version or ""
            if existing[item.name] then
                detail = detail ~= "" and (detail .. " · added") or "added"
            end
            return mark .. item.name, detail
        end,
        preview = function(item, width)
            if item.manual then
                return { item.description }
            end
            local dependency = existing[item.name]
            local pin = vcpkg.override_label(manifest, item.name)
            local status = dependency and ("Added to " .. vim.fs.basename(manifest.path)) or "Available"
            local version = pin and ("Pin " .. pin)
                or (dependency and dependency.version and ("Minimum " .. dependency.version))
                or ("Catalogue " .. (item.version or "—"))
            local lines = {
                item.name,
                ("%s · %s"):format(status, version),
            }
            local line = ""
            for word in item.description:gmatch("%S+") do
                local next_line = line == "" and word or (line .. " " .. word)
                if line ~= "" and vim.fn.strdisplaywidth(next_line) > width then
                    lines[#lines + 1] = line
                    line = word
                else
                    line = next_line
                end
            end
            if line ~= "" then
                lines[#lines + 1] = line
            end
            if installed[item.name] then
                lines[#lines + 1] = "Installed " .. installed[item.name]
            end
            if dependency and #dependency.features > 0 then
                lines[#lines + 1] = "Features " .. table.concat(dependency.features, ", ")
            end
            return lines
        end,
        on_choice = function(item, needle, position)
            local return_to_results = reopen(needle, position)
            if item.manual then
                manual_port(needle:match("^[a-z0-9%-]+$") and needle or nil, return_to_results)
            elseif existing[item.name] then
                open_dependency(manifest, existing[item.name], return_to_results)
            else
                open_port(manifest, item.name, return_to_results, { features = {}, info = item })
            end
        end,
        on_close = back,
    })
    return handle
end

open_dependencies = function(manifest)
    open_screen({
        title = "vcpkg — dependencies",
        items = dependency_list_items(manifest),
        footer = "<CR> edit · / find · a add · f features · v versions · d remove · ? keys",
        keymaps = {
            [ADD] = function()
                browse_catalogue(manifest, function()
                    open_dependencies(manifest)
                end)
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
                open_version_settings(manifest, item and item.dependency)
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
    { "<Tab>", "switch between Added and All in the browser" },
    { "<C-t>", "mark or unmark a package" },
    { "<C-a>/<C-d>", "add or remove the marked packages, or use the highlighted package" },
    { "<C-o>", "project actions, including manifest and CMake output" },
    { "<C-r>", "reload the catalogue and installed state" },
    { "/", "search the entries on this screen" },
    { "f", "pick the features of the highlighted dependency" },
    { "v", "manage the minimum version or exact pin of the highlighted dependency" },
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
            label = "Add packages…",
            hint = "search the full catalogue by name or description",
            run = function()
                browse_catalogue(manifest)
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

local function find_from_cmake(manifest, back)
    local buffer = require("orchlaunch.terminal").buffer()
    local lines = buffer and vim.api.nvim_buf_get_lines(buffer, 0, -1, false) or {}
    local names, seen = {}, {}
    for _, line in ipairs(lines) do
        local name = line:match('provided by%s+"([%w_.+-]+)"')
            or line:match("Could NOT find%s+([%w_.+-]+)")
            or line:match('Find([%w_.+-]+)%.cmake"')
        if name and not seen[name:lower()] then
            names[#names + 1] = name
            seen[name:lower()] = true
        end
    end
    local function search(name)
        if name then
            browse_catalogue(manifest, back, name)
        else
            back()
        end
    end
    if #names == 0 then
        menu.input({ title = "Find a missing CMake package", prompt = "package or library name" }, search)
        return
    end
    local items = {}
    for _, name in ipairs(names) do
        items[#items + 1] = {
            label = name,
            hint = "search the vcpkg catalogue",
            run = function()
                search(name)
            end,
        }
    end
    open_screen({ title = "Missing CMake packages", items = items, on_close = back })
end

local function select_checkout(back)
    menu.input({
        title = "vcpkg — Use a local checkout",
        prompt = "checkout directory",
        default = vcpkg.root() or "",
    }, function(value)
        local root = non_empty(value)
        if not root then
            back()
            return
        end
        root = vim.uv.fs_realpath(vim.fn.expand(root))
        if not root or vim.fn.isdirectory(vim.fs.joinpath(root, "ports")) == 0 then
            menu.notify("Choose a vcpkg directory containing ports/", WARN)
            back()
            return
        end
        local state = require("orchlaunch.state")
        local name = state.is_loaded() and state.active_cmake_profile() or nil
        local profile = name and state.cmake_profile(name)
        if profile then
            local updated = vim.deepcopy(profile)
            updated.environment = updated.environment or {}
            updated.environment.VCPKG_ROOT = root
            state.update_cmake_profile(name, updated)
            if not state.save() then
                state.update_cmake_profile(name, profile)
                back()
                return
            end
        else
            vim.env.VCPKG_ROOT = root
        end
        vcpkg.reset_catalogue()
        back()
    end)
end

local function link_vcpkg_toolchain(back)
    local state = require("orchlaunch.state")
    local root = vcpkg.root()
    local toolchain = root and vim.fs.joinpath(root, "scripts", "buildsystems", "vcpkg.cmake")
    local profile_name = state.is_loaded() and state.active_cmake_profile() or nil
    local profile = profile_name and state.cmake_profile(profile_name)
    if not profile or not toolchain or vim.fn.filereadable(toolchain) == 0 then
        menu.notify("An active OrchLaunch CMake profile and a vcpkg checkout are required", WARN)
        back()
        return
    end

    local cmake = require("orchlaunch.cmake")
    local preset = cmake.resolved("configure") or {}
    local cache = preset.cacheVariables or {}
    local spec = cmake.configure_spec()
    local env = spec.env or {}
    local configured = preset.toolchainFile or cache.CMAKE_TOOLCHAIN_FILE or env.CMAKE_TOOLCHAIN_FILE
    for _, arg in ipairs(spec.args) do
        if arg:match("^%-DCMAKE_TOOLCHAIN_FILE[:=]") or arg == "--toolchain" or arg:match("^%-%-toolchain=") then
            configured = arg
            break
        end
    end
    if configured then
        menu.notify("The active CMake profile already selects a toolchain file", WARN)
        back()
        return
    end

    local updated = vim.deepcopy(profile)
    updated.configure_args = updated.configure_args or {}
    updated.configure_args[#updated.configure_args + 1] = "-DCMAKE_TOOLCHAIN_FILE=" .. toolchain
    state.update_cmake_profile(profile.name, updated)
    local ok = state.save()
    if not ok then
        state.update_cmake_profile(profile.name, profile)
    else
        menu.notify("Linked vcpkg to CMake profile " .. profile.name, INFO)
    end
    back()
end

local function update_checkout(manifest, back)
    local root = vcpkg.root()
    if not root or not vim.uv.fs_stat(vim.fs.joinpath(root, ".git")) then
        menu.notify("The vcpkg catalogue has no local Git checkout to update", WARN)
        back()
        return
    end
    local origin = vim.api.nvim_get_current_win()
    local buffer = vim.api.nvim_get_current_buf()
    local function resume()
        if vim.api.nvim_get_current_win() == origin and vim.api.nvim_get_current_buf() == buffer then
            back()
        end
    end
    local ok, err = pcall(vim.system, { "git", "-C", root, "pull", "--ff-only" }, {
        text = true,
        timeout = 60000,
    }, vim.schedule_wrap(function(result)
        if result.code ~= 0 then
            menu.notify(non_empty(result.stderr) or "Could not update vcpkg", ERROR)
            resume()
            return
        end
        vcpkg.reset_catalogue()
        vcpkg.load_search_index(vim.fs.dirname(manifest.path), function()
            menu.notify("vcpkg checkout updated", INFO)
            resume()
        end, true)
    end))
    if not ok then
        menu.notify(tostring(err), ERROR)
        back()
    else
        menu.notify("Updating vcpkg checkout…", INFO)
    end
end

open_project_actions = function(manifest, back, manual)
    local items = vim.tbl_filter(function(item)
        return item.label ~= "Add packages…" and item.label ~= "Find dependency…"
    end, main_items(manifest))
    if manual then
        table.insert(items, 2, { label = "Add a port by name…", run = manual })
    end
    if can_switch_profile() then
        table.insert(items, 2, {
            label = "Switch CMake profile…",
            hint = profile_state().active_cmake_profile(),
            run = function()
                switch_profile(back)
            end,
        })
    end
    table.insert(items, #items, {
        label = "CMake output",
        run = function()
            if not require("orchlaunch.terminal").focus() then
                menu.notify("No CMake output yet", INFO)
                back()
            end
        end,
    })
    table.insert(items, #items, {
        label = "Find missing packages from CMake…",
        run = function()
            find_from_cmake(manifest, back)
        end,
    })
    table.insert(items, #items, {
        label = "vcpkg catalogue log",
        run = function()
            local lines = vcpkg.search_log(vim.fs.dirname(manifest.path))
            if not lines then
                menu.notify("No vcpkg command output yet", INFO)
                back()
                return
            end
            local buffer = vim.api.nvim_create_buf(false, true)
            vim.bo[buffer].bufhidden = "wipe"
            vim.api.nvim_buf_set_lines(buffer, 0, -1, false, lines)
            vim.bo[buffer].modifiable = false
            vim.keymap.set("n", "q", function()
                if vim.api.nvim_buf_is_valid(buffer) then
                    vim.api.nvim_buf_delete(buffer, { force = true })
                end
                back()
            end, { buffer = buffer, desc = "Return to packages" })
            vim.api.nvim_set_current_buf(buffer)
        end,
    })
    table.insert(items, #items, {
        label = "Use a local vcpkg checkout…",
        hint = vcpkg.root() or "choose the directory containing ports/",
        run = function()
            select_checkout(back)
        end,
    })
    table.insert(items, #items, {
        label = "Link vcpkg to active CMake profile",
        run = function()
            link_vcpkg_toolchain(back)
        end,
    })
    table.insert(items, #items, {
        label = "Update vcpkg checkout",
        hint = "fast-forward the local repository and reload the catalogue",
        run = function()
            update_checkout(manifest, back)
        end,
    })
    table.insert(items, #items, {
        label = "CMake profiles and toolchain…",
        run = function()
            vim.cmd.OrchLaunchCMake()
        end,
    })
    open_screen({
        title = "vcpkg — Project actions",
        items = items,
        footer = "Enter select · Esc back to packages",
        on_close = back,
    })
end

open_main = function(manifest)
    return browse_catalogue(manifest)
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

local function create_manifest(dir, names, back)
    menu.input({
        title = "vcpkg — New manifest",
        prompt = "package name",
        default = vim.fs.basename(dir),
    }, function(name)
        name = non_empty(name)
        if not name then
            back()
            return
        end
        local created, err = vcpkg.create(dir, name, names)
        if not created then
            menu.notify(tostring(err), ERROR)
            back()
            return
        end
        menu.notify("Created " .. manifest_label(created), INFO)
        open_main(created)
    end)
end

local function import_classic_packages(dir)
    local packages = vcpkg.classic_installed()
    if next(packages) == nil then
        menu.notify("No packages found in the classic vcpkg install tree", INFO)
        M.open()
        return
    end
    local index = {}
    for name, version in pairs(packages) do
        index[name] = { description = "", version = version }
    end
    local marked = {}
    local handle
    handle = require("orchlaunch.ui.finder").open({
        title = "vcpkg — Import classic packages",
        status = function()
            return ("Import installed packages · %d marked"):format(vim.tbl_count(marked))
        end,
        footer = "^T mark · ^A create manifest · Esc back",
        source = function(query)
            return vcpkg.search(query, math.huge, index)
        end,
        format = function(item)
            return (marked[item.name] and "● " or "  ") .. item.name, item.version
        end,
        actions = {
            ["<C-t>"] = function(item)
                if item then
                    marked[item.name] = not marked[item.name] or nil
                    handle.refresh()
                end
            end,
            ["<C-a>"] = function(_, _, _, close)
                local names = vim.tbl_keys(marked)
                if #names == 0 then
                    menu.notify("Mark packages to import with Ctrl-T", INFO)
                    return
                end
                table.sort(names)
                close()
                create_manifest(dir, names, M.open)
            end,
        },
        on_close = M.open,
    })
end

--- Opens the manifest screen; offers to create `vcpkg.json` when it is missing.
---@return any? handle browser or manifest creation menu
function M.open()
    vcpkg.reset_catalogue()
    local manifest, err = vcpkg.load()
    if not manifest then
        menu.notify(tostring(err), ERROR)
        return nil
    end

    if manifest.exists then
        if manifest.had_comments then
            menu.notify("vcpkg.json has comments; saving from the menu rewrites it without them", WARN)
        end
        return open_main(manifest)
    end

    local dir = vcpkg.dir()
    local items = {
        { separator = true, label = "no vcpkg.json in " .. vim.fn.fnamemodify(dir, ":~:.") },
        {
            label = "Create vcpkg manifest…",
            hint = vcpkg.FILE,
            run = function()
                create_manifest(dir, nil, M.open)
            end,
        },
        {
            label = "Import classic packages…",
            hint = "select installed packages for a new vcpkg.json",
            run = function()
                import_classic_packages(dir)
            end,
        },
        {
            label = "Open " .. vim.fn.fnamemodify(dir, ":~:."),
            run = function()
                vim.cmd("edit " .. vim.fn.fnameescape(dir))
            end,
        },
    }
    if can_switch_profile() then
        table.insert(items, 2, {
            label = "Switch CMake profile…",
            run = function()
                switch_profile(M.open)
            end,
        })
    end
    local state = profile_state()
    local profile = state and state.active_cmake_profile()
    return open_screen({
        title = profile and ("vcpkg · " .. profile) or "vcpkg manifest",
        items = items,
        footer = "q close",
    })
end

return M
