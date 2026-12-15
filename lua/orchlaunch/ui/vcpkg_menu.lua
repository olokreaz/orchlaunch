-- OrchLaunch — the vcpkg manifest screen.
--
-- A nui.nvim menu (through `orchlaunch.ui.menu`, which falls back to the
-- keyboard picker when nui is absent) for the project's `vcpkg.json`:
--
--   Dependencies (N)      list ports with their constraints + what they are
--   Add packages…         search the catalogue by name and description,
--                         then add a port or manage a manifest dependency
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

local open_main, open_dependencies, open_dependency, open_fields, open_help
local open_overrides, open_port, dependency_record, browse_catalogue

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

--- Save a versioned edit and its initial baseline together.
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

    local installed = vcpkg.installed_version(name)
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
            remove_dependency(manifest, dependency)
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
                remove_dependency(manifest, dependency)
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

--- Browses available ports and opens the corresponding add or edit screen.
browse_catalogue = function(manifest, back, query, initial_index)
    back = back or function()
        open_main(manifest)
    end

    local function manual_port(default, return_to_results)
        menu.input({
            title = "vcpkg — add dependency",
            prompt = "port name",
            default = default or "",
        }, function(name)
            name = non_empty(name)
            if not name or not name:match("^[a-z0-9][a-z0-9%-]*$") then
                if name then
                    menu.notify("use a vcpkg port name such as libcurl or boost-filesystem", WARN)
                end
                return_to_results()
                return
            end
            local record = dependency_record(manifest, name)
            if record then
                open_dependency(manifest, record, return_to_results)
            else
                open_port(manifest, name, return_to_results)
            end
        end)
    end

    local index
    local handle
    local existing = {}
    local extras = {}
    for _, dependency in ipairs(vcpkg.dependencies(manifest)) do
        existing[dependency.name] = dependency
        extras[#extras + 1] = { name = dependency.name, description = "" }
    end
    local function load(refresh)
        index = nil
        if handle then
            handle.refresh()
        end
        vcpkg.load_search_index(vim.fs.dirname(manifest.path), function(loaded)
            index = loaded
            if handle then
                handle.refresh()
            end
        end, refresh)
    end
    load(false)
    local installed = vcpkg.installed()
    local finder = require("orchlaunch.ui.finder")
    handle = finder.open({
        title = "vcpkg — Add packages",
        empty = function()
            return "Loading vcpkg catalogue…"
        end,
        on_refresh = function()
            load(true)
        end,
        query = query,
        initial_index = initial_index,
        footer = "<CR> configure · ↑/↓ move · <C-r> refresh · <Esc> back",
        source = function(needle)
            if not index then
                return {}
            end
            local results = vcpkg.search(needle, math.huge, index)
            for _, item in ipairs(extras) do
                local _, matched = vcpkg.score(needle, item.name, item.description)
                if not index[item.name] and (vim.trim(needle) == "" or matched > 0) then
                    results[#results + 1] = item
                end
            end

            if #results == 0 then
                local hint = next(index) == nil and "catalogue unavailable · check VCPKG_ROOT"
                    or "no matching packages · enter a port name manually"
                return { { name = "Enter port name…", description = hint, manual = true } }
            end
            return results
        end,
        format = function(item)
            local state = existing[item.name] and " · manifest" or ""
            local detail = item.version and (item.version .. " · " .. item.description) or item.description
            return item.name .. state, detail
        end,
        preview = function(item, width)
            if item.manual then
                return { item.description }
            end
            local dependency = existing[item.name]
            local pin = vcpkg.override_label(manifest, item.name)
            local status = {
                item.version and ("Catalogue " .. item.version) or "Version unavailable",
                installed[item.name] and ("installed " .. installed[item.name]) or "not installed",
                pin and ("pinned " .. pin)
                    or (dependency and dependency.version and ("minimum " .. dependency.version))
                    or (dependency and "in manifest" or "available to add"),
            }
            local lines = { table.concat(status, " · ") }
            local description = ""
            for word in item.description:gmatch("%S+") do
                local next_line = description == "" and word or (description .. " " .. word)
                if description ~= "" and vim.fn.strdisplaywidth(next_line) > width then
                    lines[#lines + 1] = description
                    if #lines == 3 then
                        lines[3] = lines[3] .. "…"
                        return lines
                    end
                    description = word
                else
                    description = next_line
                end
            end
            if description ~= "" then
                lines[#lines + 1] = description
            end
            return lines
        end,
        on_choice = function(item, needle, position)
            local return_to_results = function()
                browse_catalogue(manifest, back, needle, position)
            end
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
    { "a", "browse packages by name and description" },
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

open_main = function(manifest)
    open_screen({
        title = "vcpkg manifest",
        items = main_items(manifest),
        footer = "<CR> select · a add · / find · o open · x configure · ? keys · q close",
        keymaps = {
            [ADD] = function()
                browse_catalogue(manifest)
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
