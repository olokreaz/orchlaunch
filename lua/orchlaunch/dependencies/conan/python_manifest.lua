-- Python recipes have their own AST adapter. The subprocess parses source only;
-- the normal Conan graph/install commands are responsible for evaluating it.
local M = {}
local script = vim.fs.joinpath(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)), "recipe.py")
local sections = { requires = "host", tool_requires = "build", test_requires = "test" }
local template = [[from conan import ConanFile
from conan.tools.cmake import cmake_layout


class Project(ConanFile):
    settings = "os", "arch", "compiler", "build_type"
    generators = "CMakeDeps", "CMakeToolchain"

    def layout(self):
        cmake_layout(self)
]]

local function parse(source, change)
    local python = vim.fn.exepath("python3")
    if python == "" then
        python = vim.fn.exepath("python")
    end
    if python == "" then
        return nil, "Python 3 is required to edit conanfile.py"
    end
    local ok, result = pcall(function()
        return vim.system({ python, "-I", script }, {
            stdin = vim.json.encode({ source = source, change = change }),
            text = true,
        }):wait(5000)
    end)
    if not ok then
        return nil, tostring(result)
    end
    if result.code ~= 0 then
        return nil, vim.trim(result.stderr or "Could not parse Python recipe")
    end
    local decoded, data = pcall(vim.json.decode, result.stdout or "")
    if not decoded or type(data) ~= "table" then
        return nil, "Invalid Python recipe analysis"
    end
    if data.error then
        return nil, "Python recipe: " .. data.error
    end
    return data
end

function M.open(path, text)
    local document = { path = path, exists = text ~= nil, format = "python", data = { source = text or "" } }
    if text then
        local result, err = parse(text)
        document.analysis, document.parse_error = result and result.analysis or nil, err
        return document, err, text
    end
    return document, nil, nil
end

function M.scan(document)
    local dependencies, options = {}, {}
    local analysis = document.analysis or {}
    local manifest = require("orchlaunch.dependencies.conan.manifest")
    for _, entry in ipairs(analysis.dependencies or {}) do
        local ref = manifest.reference(entry.full)
        if ref then
            ref.section, ref.context, ref.line = entry.section, entry.context, entry.line
            ref.selector, ref.source, ref.editable = entry.selector, entry.source, entry.editable
            dependencies[#dependencies + 1] = ref
        end
    end
    for name, value in pairs(analysis.options or {}) do
        options[name] = value
    end
    return dependencies, options
end

function M.edit(document, change)
    local manifest = require("orchlaunch.dependencies.conan.manifest")
    local source = document.data.source
    if change.kind == "create" then
        if document.exists or source ~= "" then
            return false, "The Conan recipe already exists"
        end
        local result, err = parse(template)
        if not result then
            return false, err
        end
        document.data.source, document.analysis, document.parse_error = result.source, result.analysis, nil
        return true
    end
    if document.parse_error then
        return false, document.parse_error
    end
    local row = change.row
    local ref = row and row.reference
    local action = { kind = change.kind }
    if change.kind == "add" then
        local reference = manifest.reference(change.reference or change.name or "")
        if not reference then
            return false, "Enter a Conan reference such as zlib/1.3.2"
        end
        action.reference, action.section = reference.full, change.section or "requires"
        if not sections[action.section] then
            return false, "Unknown Conan requirement type"
        end
        if not document.exists and source == "" then
            source = template
        end
    elseif change.kind == "option" then
        if not ref or type(change.name) ~= "string" or not change.name:match("^[%w_]+$") then
            return false, "Invalid Conan option"
        end
        local key = ref.name .. "/*" .. ref.scope .. ":" .. change.name
        local _, options = M.scan(document)
        if not options[key] and ref.scope == "" and options[ref.name .. ":" .. change.name] then
            key = ref.name .. ":" .. change.name
        end
        local value = change.value
        if type(value) == "boolean" then
            value = value and "True" or "False"
        elseif type(value) == "number" then
            value = tostring(value)
        end
        if value ~= nil and (type(value) ~= "string" or value:find("[%c]")) then
            return false, "Invalid Conan option"
        end
        action.key, action.value = key, value
    elseif change.kind == "remove" or change.kind == "version" or change.kind == "resolve_update" then
        if not ref or ref.editable == false or not ref.selector then
            return false, "This dependency is computed dynamically or ambiguous; open the Python recipe to edit it."
        end
        local found
        for _, dependency in ipairs(M.scan(document)) do
            if dependency.selector == ref.selector and dependency.editable then
                found = dependency
                break
            end
        end
        if not found then
            return false, "The selected requirement has changed"
        end
        action.selector = found.selector
        if change.kind == "resolve_update" then
            document.updates = document.updates or {}
            document.updates[found.name] = true
            return true
        elseif change.kind == "version" then
            local value = change.value
            if type(value) ~= "string" then
                return false, "Enter a valid Conan version"
            end
            if change.mode == "range" and value:sub(1, 1) ~= "[" then
                value = "[" .. value .. "]"
            end
            local version, revision = value:match("^(.-)(#[%w_.%-]+)$")
            local reference =
                manifest.reference(found.name .. "/" .. (version or value) .. found.scope .. (revision or ""))
            if not reference or reference.range ~= (change.mode == "range") then
                return false, "Enter a valid Conan version or range"
            end
            action.reference = reference.full
        end
        action.clear_update = found.name
    else
        return false, "Unsupported Python recipe edit"
    end
    local result, err = parse(source, action)
    if not result then
        return false, err
    end
    document.data.source, document.analysis = result.source, result.analysis
    if action.clear_update and document.updates then
        document.updates[action.clear_update] = nil
    end
    return true
end

return M
