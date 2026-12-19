local h = require("harness")
local orch = require("orchlaunch")
local global = require("orchlaunch.global")
local config = require("orchlaunch.config")
local lite = require("jsonschema_lite")

local root = h.tempdir()
local folder = h.tempdir() .. "/global settings #1 [test]"
orch.setup({ root = root, global_config_dir = folder, silent = true })
orch.create_project(root)
local schemas = require("orchlaunch.schemas")
local definitions = {}
for _, entry in ipairs(schemas.mappings()) do
    local name = vim.fs.basename(vim.uri_to_fname(entry.url)):match("^(.*)%.schema%.json$")
    definitions[name] = vim.json.decode(h.read(vim.uri_to_fname(entry.url)))
end
local function validate(name, value, expected)
    local errors = lite.validate_text(definitions[name], value)
    h.eq(name .. " validates " .. value, #errors == 0, expected)
end
validate("settings", '{"ui":{"completion":{"providers":[],"variables":{"src":"sourceDir"}}}}', true)
validate("settings", '{"ui":{"edit":{"window":"invalid"}}}', false)
validate("settings", '{"ui":{"completion":{"backend":"invalid"}}}', false)
validate(
    "language_engine",
    '{"$schema":"file:///test","cpp":{"completion":{"enabled":true,"ranking":{"local_variables":90}}}}',
    true
)
validate("language_engine", '{"cpp":{"completion":{"filters":{"macros":"false"}}}}', false)
h.contains(
    "empty providers serialize as array",
    config.stringify({ ui = { completion = { providers = {} } } }),
    '"providers": []'
)

if vim.fn.executable("vscode-json-language-server") ~= 1 then
    print("NOTE: jsonls not installed; skipping live completion requests")
    h.done("settings schemas")
    return
end

local function open(path, content)
    h.write(path, content)
    vim.cmd("edit! " .. vim.fn.fnameescape(path))
    vim.bo.filetype = "json"
    return vim.api.nvim_get_current_buf()
end

local first = open(global.path("settings"), "{}")
local id = vim.lsp.start({
    name = "jsonls",
    cmd = { "vscode-json-language-server", "--stdio" },
    root_dir = root,
    capabilities = { textDocument = { completion = { completionItem = { snippetSupport = true } } } },
    settings = { json = { validate = { enable = true } } },
}, { bufnr = first })
local client
h.check(
    "jsonls initializes",
    vim.wait(10000, function()
        client = vim.lsp.get_client_by_id(id)
        return client and client.initialized
    end, 50)
)

local function complete(path, source, expected)
    local start = assert(source:find("@", 1, true))
    source = source:sub(1, start - 1) .. source:sub(start + 1)
    local buf = open(path, source)
    vim.lsp.buf_attach_client(buf, id)
    local result
    local params = { textDocument = { uri = vim.uri_from_bufnr(buf) }, position = { line = 0, character = start - 1 } }
    vim.wait(200)
    local done, response
    local function receive(err, value)
        done, response = true, value
        if err then
            print(vim.inspect(err))
        end
    end
    if vim.fn.has("nvim-0.11") == 1 then
        client:request("textDocument/completion", params, receive, buf)
    else
        client.request("textDocument/completion", params, receive, buf)
    end
    vim.wait(5000, function()
        return done
    end, 50)
    result = response and (response.items or response) or {}
    local labels = vim.tbl_map(function(item)
        return item.label
    end, result)
    local all = true
    for _, name in ipairs(expected) do
        if not vim.tbl_contains(labels, name) and not vim.tbl_contains(labels, '"' .. name .. '"') then
            all = false
        end
    end
    h.check(
        vim.fs.basename(path) .. " completion at " .. source .. " offers " .. table.concat(expected, ", "),
        all,
        vim.inspect(labels)
    )
end

for _, dir in ipairs({ folder, root .. "/.orch" }) do
    local settings = dir .. "/settings.json"
    local engine = dir .. "/language_engine.json"
    complete(settings, "{@}", { "ui", "runner", "conan", "vcpkg" })
    complete(settings, '{"ui":{@}}', { "edit", "completion", "picker", "backend", "virtual_text" })
    complete(settings, '{"ui":{"edit":{@}}}', { "window", "fold_others", "close_on_write" })
    complete(settings, '{"ui":{"edit":{"window":@}}}', { "float", "split", "vsplit", "tab" })
    complete(settings, '{"ui":{"completion":{@}}}', { "enabled", "backend", "auto", "providers", "variables" })
    complete(settings, '{"ui":{"completion":{"backend":@}}}', { "native", "blink" })
    complete(settings, '{"ui":{"completion":{"providers":[@]}}}', { "macros", "paths" })
    complete(settings, '{"ui":{"completion":{"variables":{"src":@}}}}', { "sourceDir", "cmake_dir", "globalOrch" })
    complete(settings, '{"runner":{"cmake_terminal":@}}', { "auto", "true", "false" })
    complete(engine, "{@}", { "cpp" })
    complete(engine, '{"cpp":{@}}', {
        "sync",
        "completion",
        "inlay_hints",
        "include_cleaner",
        "args",
        "fallback_flags",
        "settings",
        "capabilities",
        "initialize_options",
        "file_status",
        "inactive_regions",
    })
    complete(engine, '{"cpp":{"completion":{@}}}', { "enabled", "ranking", "filters", "auto_include", "menu" })
    complete(engine, '{"cpp":{"completion":{"ranking":{@}}}}', {
        "project_symbols",
        "local_variables",
        "class_members",
        "standard_library",
        "external_libraries",
        "mode",
        "adaptive",
    })
    complete(engine, '{"cpp":{"completion":{"ranking":{"mode":@}}}}', { "static", "adaptive" })
    complete(
        engine,
        '{"cpp":{"completion":{"ranking":{"adaptive":{@}}}}}',
        { "context", "type_matching", "frequency", "recency", "active_target" }
    )
    complete(
        engine,
        '{"cpp":{"completion":{"menu":{@}}}}',
        { "enabled", "width_percent", "max_width_percent", "details" }
    )
    complete(engine, '{"cpp":{"completion":{"filters":{@}}}}', { "namespaces", "deprecated", "macros" })
    complete(engine, '{"cpp":{"completion":{"ranking":{"project_symbols":@}}}}', { "100" })
    complete(engine, '{"cpp":{"completion":{"filters":{"namespaces":[@]}}}}', { "std::__detail" })
    complete(engine, '{"cpp":{"include_cleaner":@}}', { "strict", "suggest", "false" })
    complete(engine, '{"cpp":{"inlay_hints":{@}}}', { "Enabled", "ParameterNames", "DeducedTypes" })
    complete(engine, '{"cpp":{"completion":{"filters":{"macros":@}}}}', { "true", "false" })
    complete(engine, '{"cpp":{"settings":{@}}}', { "InlayHints", "IncludeCleaner", "Diagnostics" })
    complete(engine, '{"cpp":{"settings":{"Diagnostics":{"ClangTidy":{@}}}}}', { "Add", "Remove" })
    complete(engine, '{"cpp":{"initialize_options":{@}}}', { "clangdFileStatus", "fallbackFlags" })
    complete(engine, '{"cpp":{"args":[@]}}', { "--background-index", "--clang-tidy" })
end
for _, path in ipairs({ root .. "/.orch/conan.json", root .. "/.orch-conan.json" }) do
    complete(path, "{@}", { "manifest", "output", "host", "build", "host_settings", "profile_options" })
    complete(path, '{"profile_options":{@}}', { "host", "build" })
    complete(path, '{"host_settings":{"build_type":@}}', { "Debug", "Release" })
end
client:stop()
h.done("settings JSON completion")
