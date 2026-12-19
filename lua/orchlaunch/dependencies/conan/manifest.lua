-- Line-oriented edits keep conanfile.txt comments, section order and unrelated
-- generators, layouts and options intact.
local M = {}
local sections = { requires = "host", tool_requires = "build", test_requires = "test" }

function M.read(path)
    local file = io.open(path, "rb")
    if not file then return nil end
    local text = file:read("*a")
    file:close()
    return text
end

function M.reference(value)
    local name, rest = value:match("^([%w_.%-]+)/(.+)$")
    if not name or #name < 2 or name:find("%u") then return nil end

    local version, suffix
    if rest:sub(1, 1) == "[" then
        version, suffix = rest:match("^(%[[^%]]+%])(.*)$")
    else
        version, suffix = rest:match("^([%w_.+%-]+)(.*)$")
    end
    if not version then return nil end
    local scope, revision = suffix:match("^(@[%w_.%-]+/[%w_.%-]+)(.*)$")
    if not scope then
        scope, revision = "", suffix
    end
    if revision ~= "" and not revision:match("^#[%w_.%-]+$") then return nil end
    if version:sub(1, 1) == "[" and revision ~= "" then return nil end
    if version:find("[%c#@/]") then return nil end
    return {
        full = value, identity = name .. scope, name = name, version = version,
        scope = scope, revision = revision, range = version:sub(1, 1) == "[",
    }
end

local function content(line)
    local body, comment = line:match("^(.-)(%s+#.*)$")
    return vim.trim(body or line), comment or ""
end

local function parse_lines(text)
    local newline = text:find("\r\n", 1, true) and "\r\n" or "\n"
    local lines = text == "" and {} or vim.split(text:gsub("\r\n", "\n"), "\n", { plain = true })
    local trailing = lines[#lines] == ""
    if trailing then table.remove(lines) end
    return lines, newline, trailing
end

function M.open(path)
    local text = M.read(path)
    if not text and vim.uv.fs_stat(path) then return nil, "Cannot read " .. path end
    if path:match("%.py$") then return require("orchlaunch.dependencies.conan.python_manifest").open(path, text) end
    local bom = text and text:sub(1, 3) == "\239\187\191" and text:sub(1, 3) or ""
    local lines, newline, trailing = parse_lines((text or ""):sub(#bom + 1))
    local document = { path = path, exists = text ~= nil, data = { lines = lines }, newline = newline,
        bom = bom, trailing = trailing or not text }
    return document, nil, text
end

function M.text(document)
    if document.format == "python" then return document.data.source end
    local text = document.bom .. table.concat(document.data.lines, document.newline)
    if document.trailing and #document.data.lines > 0 then return text .. document.newline end
    return text
end

function M.scan(document)
    if document.format == "python" then return require("orchlaunch.dependencies.conan.python_manifest").scan(document) end
    local current, headers, dependencies, options = nil, {}, {}, {}
    for number, line in ipairs(document.data.lines) do
        local value = content(line)
        local header = value:match("^%[([a-z_]+)%]")
        if header then
            current = header
            headers[#headers + 1] = { name = header, line = number }
        elseif value ~= "" and value:sub(1, 1) ~= "#" then
            if sections[current] then
                local reference = M.reference(value)
                if reference then
                    reference.line, reference.section, reference.context = number, current, sections[current]
                    dependencies[#dependencies + 1] = reference
                end
            elseif current == "options" then
                local key, option = value:match("^([^=]+)=(.*)$")
                if key then options[vim.trim(key)] = { line = number, value = vim.trim(option) } end
            end
        end
    end
    return dependencies, options, headers
end

local function replace(lines, number, value)
    local original = lines[number]
    local indent = original:match("^%s*")
    local _, comment = content(original:sub(#indent + 1))
    if value then
        lines[number] = indent .. value .. comment
    elseif comment ~= "" then
        lines[number] = indent .. vim.trim(comment)
    else
        table.remove(lines, number)
    end
end

local function insert(document, section, value, headers)
    local lines = document.data.lines
    for index, header in ipairs(headers) do
        if header.name == section then
            local position = headers[index + 1] and headers[index + 1].line or #lines + 1
            while position > header.line + 1 and vim.trim(lines[position - 1]) == "" do
                position = position - 1
            end
            table.insert(lines, position, value)
            return
        end
    end
    if #lines > 0 and lines[#lines] ~= "" then lines[#lines + 1] = "" end
    lines[#lines + 1] = "[" .. section .. "]"
    lines[#lines + 1] = value
end

function M.edit(document, change)
    if document.format == "python" then return require("orchlaunch.dependencies.conan.python_manifest").edit(document, change) end
    local dependencies, options, headers = M.scan(document)
    local lines, row = document.data.lines, change.row

    if change.kind == "create" then
        if document.exists or #lines ~= 0 then return false, "The Conan manifest already exists" end
        document.data.lines = { "[requires]", "", "[generators]", "CMakeDeps", "CMakeToolchain" }
        return true
    elseif change.kind == "add" then
        local reference = M.reference(change.reference or change.name or "")
        if not reference then return false, "Enter a Conan reference such as zlib/1.3.2" end
        local section = change.section or "requires"
        if not sections[section] then return false, "Unknown Conan requirement type" end
        for _, dependency in ipairs(dependencies) do
            if dependency.section == section and dependency.name == reference.name then
                return false, reference.name .. " already appears in [" .. section .. "]"
            end
        end
        if not document.exists and #lines == 0 then
            document.data.lines = { "[requires]", "", "[generators]", "CMakeDeps", "CMakeToolchain" }
            local _, _, new_headers = M.scan(document)
            headers = new_headers
        end
        insert(document, section, reference.full, headers)
        return true
    elseif change.kind == "option" then
        local value = change.value
        if not row or not change.name:match("^[%w_]+$") or (value and (value:find("[%c]") or value:find("%s+#"))) then
            return false, "Invalid Conan option"
        end
        local name, scope = row.reference.name, row.reference.scope
        local key = name .. "/*" .. scope .. ":" .. change.name
        local existing = options[key]
        if not options[key] and scope == "" and options[name .. ":" .. change.name] then
            key, existing = name .. ":" .. change.name, options[name .. ":" .. change.name]
        end
        if existing then
            replace(lines, existing.line, value and (key .. "=" .. value) or nil)
        elseif value then
            insert(document, "options", key .. "=" .. value, headers)
        end
        return true
    end

    local entry
    for _, dependency in ipairs(dependencies) do
        if row and dependency.section == row.reference.section and dependency.full == row.reference.full then
            entry = dependency
            break
        end
    end
    if not entry then return false, "The selected requirement has changed" end
    if change.kind == "remove" then
        replace(lines, entry.line, nil)
        if document.updates then document.updates[entry.name] = nil end
    elseif change.kind == "resolve_update" then
        document.updates = document.updates or {}
        document.updates[entry.name] = true
    elseif change.kind == "version" then
        local value = change.value
        if change.mode == "range" and value:sub(1, 1) ~= "[" then value = "[" .. value .. "]" end
        local version, revision = value:match("^(.-)(#[%w_.%-]+)$")
        local reference = M.reference(entry.name .. "/" .. (version or value) .. entry.scope .. (revision or ""))
        if not reference or reference.range ~= (change.mode == "range") then
            return false, "Enter a valid Conan version or range"
        end
        replace(lines, entry.line, reference.full)
        if document.updates then document.updates[entry.name] = nil end
    else
        return false, "Unsupported Conan manifest edit"
    end
    return true
end

return M
