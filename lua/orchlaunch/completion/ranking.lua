-- Client-side completion policy. Classification uses positive evidence and
-- leaves items with insufficient metadata in clangd's original order.
local M = {}
local api = vim.api
local kinds = vim.lsp.protocol.CompletionItemKind
local adaptive = require("orchlaunch.completion.adaptive")
local cache, symbols, waiting, compile_cache, pending, symbol_paths = {}, {}, {}, {}, {}, {}
local standard_headers = {}
for _, name in
    ipairs(
        vim.split(
            "algorithm array atomic bit bitset chrono compare complex concepts condition_variable coroutine cstddef cstdint cstdio cstdlib cstring deque exception filesystem format forward_list functional future initializer_list iomanip ios iostream istream iterator limits list map memory mutex new numbers numeric optional ostream queue random ranges ratio regex scoped_allocator set shared_mutex span sstream stack stdexcept stop_token string string_view thread tuple type_traits typeindex typeinfo unordered_map unordered_set utility variant vector version",
            " "
        )
    )
do
    standard_headers[name] = true
end

local function text(value)
    if type(value) == "string" then
        return value
    end
    if type(value) == "table" and type(value.value) == "string" then
        return value.value
    end
    return ""
end

local function candidate(item)
    local label = item.filterText or item.label or ""
    return label:match("([%a_][%w_]*)%s*$") or label:match("([%a_][%w_]*)") or label
end

local function namespace(item, ctx)
    for _, value in ipairs({ item.label or "", item.insertText or "", item.textEdit and item.textEdit.newText or "" }) do
        local qualified = value:match("([%w_]+::[%w_:]+)")
        if qualified then
            return qualified:match("^(.*)::[^:]+$")
        end
    end
    return ctx.namespace and ctx.namespace:gsub("^::", "") or nil
end

local function within(path, root)
    return root and (path == root or vim.startswith(path, root .. "/"))
end

local function item_header(item)
    local doc = text(item.documentation)
    local header = doc:match("From%s+`([^`]+)`") or doc:match("From%s+([^\n]+)")
    local location = type(item.location) == "table" and item.location.uri
        or (type(item.data) == "table" and item.data.uri)
    if location and type(location) == "string" and vim.startswith(location, "file:") then
        header = vim.uri_to_fname(location)
    end
    return header and vim.trim(header):gsub('^[<"]', ""):gsub('[>"]$', "") or nil
end

local function header_class(item, ctx)
    local header = item_header(item)
    if not header then
        return nil
    end
    if standard_headers[header] or header:find("/include/c%+%+/", 1) then
        return "standard_library"
    end
    if
        header:find("vcpkg_installed/", 1, true)
        or header:find(".conan2/", 1, true)
        or header:find("/usr/include/", 1, true)
    then
        return "external_libraries"
    end
    if header:sub(1, 1) == "/" then
        return within(header, ctx.root) and "project_symbols" or "external_libraries"
    end
    local known = ctx.headers and ctx.headers[header]
    if known ~= nil then
        return known or nil
    end
    for _, include in ipairs(ctx.includes or {}) do
        local found = vim.fs.joinpath(include, header)
        if vim.uv.fs_stat(found) then
            local category = within(found, ctx.root) and "project_symbols" or "external_libraries"
            if found:find("/vcpkg_installed/", 1, true) or found:find("/.conan2/", 1, true) then
                category = "external_libraries"
            end
            if ctx.headers then
                ctx.headers[header] = category
            end
            return category
        end
    end
    if ctx.headers then
        ctx.headers[header] = false
    end
end

local function declaration_name(node, buf, out)
    if not node then
        return
    end
    local kind = node:type()
    if kind == "identifier" or kind == "field_identifier" then
        out[vim.treesitter.get_node_text(node, buf)] = true
        return
    end
    local declarators = node:field("declarator")
    for _, child in ipairs(declarators) do
        declaration_name(child, buf, out)
    end
    if kind == "structured_binding_declarator" then
        for child in node:iter_children() do
            if child:named() then
                declaration_name(child, buf, out)
            end
        end
    end
end

local function local_declarations(buf, row, col)
    local names, project = {}, {}
    local expected_type
    local ok, parser = pcall(vim.treesitter.get_parser, buf)
    if not ok or not parser then
        return names, project
    end
    local parsed, trees = pcall(parser.parse, parser)
    if not parsed or not trees or not trees[1] then
        return names, project
    end
    local root = trees[1]:root()
    local node = root:named_descendant_for_range(row, math.max(0, col - 1), row, col)
    local function before(child)
        local r, c = child:start()
        return r < row or (r == row and c <= col)
    end
    local function parameters(current)
        if not current then
            return
        end
        if current:type() == "parameter_declaration" or current:type() == "optional_parameter_declaration" then
            declaration_name(current, buf, names)
            return
        end
        for child in current:iter_children() do
            if child:named() then
                parameters(child)
            end
        end
    end
    local in_return, simple_initializer = false, false
    while node do
        local kind = node:type()
        if kind == "return_statement" then
            in_return = true
        end
        if kind == "init_declarator" then
            local declarator = node:field("declarator")[1]
            simple_initializer = declarator and declarator:type() == "identifier" and node:field("value")[1] ~= nil
        end
        local return_declarator = in_return and kind == "function_definition" and node:field("declarator")[1]
        local simple_return = return_declarator and return_declarator:type() == "function_declarator"
        if not expected_type and ((kind == "declaration" and simple_initializer) or simple_return) then
            local type_node = node:field("type")[1]
            if type_node then
                expected_type = vim.treesitter.get_node_text(type_node, buf)
            end
        end
        if
            kind == "compound_statement"
            or kind == "for_statement"
            or kind == "for_range_loop"
            or kind == "if_statement"
        then
            for child in node:iter_children() do
                if child:type() == "declaration" and before(child) then
                    declaration_name(child, buf, names)
                end
            end
            if kind == "for_range_loop" then
                declaration_name(node, buf, names)
            end
        elseif kind == "function_definition" or kind == "lambda_expression" then
            local declarator = node:field("declarator")[1]
            if declarator then
                parameters(declarator)
            end
        end
        node = node:parent()
    end
    for child in root:iter_children() do
        if child:type() == "declaration" or child:type() == "function_definition" then
            declaration_name(child, buf, project)
        end
    end
    return names, project, expected_type
end

local function target_sources(filename, root)
    local state = require("orchlaunch.state")
    if not state.is_loaded() or state.root() ~= root then
        return {}
    end
    local ok, targets = pcall(require("orchlaunch.cmake").targets)
    if not ok then
        return {}
    end
    local active_name = require("orchlaunch.active").get(root)
    local active = active_name and state.configuration(active_name)
    local sources = {}
    local normalized = vim.fs.normalize(filename)
    for _, target in ipairs(targets or {}) do
        if target.source_files and (target.source_files[normalized] or (active and target.name == active.target)) then
            for path in pairs(target.source_files) do
                sources[path] = true
            end
        end
    end
    return sources
end

local function context_for(ctx, policy)
    local buf = ctx.bufnr or api.nvim_get_current_buf()
    local filename = api.nvim_buf_get_name(buf)
    local root = require("orchlaunch.project").locate(vim.fs.dirname(filename))
    if not root then
        local clients = vim.lsp.get_clients({ bufnr = buf, name = "clangd" })
        root = clients[1] and clients[1].root_dir or nil
    end
    local state = require("orchlaunch.state")
    local profile = state.is_loaded() and state.root() == root and state.active_cmake_profile() or ""
    local row = (ctx.cursor and ctx.cursor[1] or 1) - 1
    local col = ctx.cursor and ctx.cursor[2] or 0
    local tick = api.nvim_buf_get_changedtick(buf)
    local ranking = policy.ranking or {}
    local use_targets = ranking.mode == "adaptive" and (ranking.adaptive or {}).active_target ~= false
    local key = table.concat({ root or "", profile or "", tick, row, col, tostring(use_targets) }, ":")
    local current = cache[buf]
    if not current or current.key ~= key then
        local locals, project, expected_type = local_declarations(buf, row, col)
        local macro_names, included_headers = {}, {}
        for _, line in ipairs(api.nvim_buf_get_lines(buf, 0, -1, false)) do
            local include = line:match('^%s*#%s*include%s*[<"]([^>"]+)[>"]')
            if include then
                included_headers[include] = true
            end
            local name = line:match("^%s*#%s*define%s+([%a_][%w_]*)")
            if name then
                macro_names[name] = true
            end
        end
        local compile_key = table.concat({ root or "", profile or "", filename, tostring(use_targets) }, "\0")
        local metadata = compile_cache[compile_key]
        if not metadata then
            local includes = { vim.fs.dirname(filename) }
            if root then
                vim.list_extend(includes, { root, vim.fs.joinpath(root, "include") })
            end
            if state.is_loaded() and state.root() == root then
                local ok, changes = pcall(require("orchlaunch.cmake").read_compile_commands)
                local command = ok and changes and changes[filename]
                if command then
                    local argv = command.compilationCommand or {}
                    for index, arg in ipairs(argv) do
                        local dir = arg:match("^-I(.+)$") or ((arg == "-I" or arg == "-isystem") and argv[index + 1])
                        if dir then
                            if dir:sub(1, 1) ~= "/" then
                                dir = vim.fs.joinpath(command.workingDirectory, dir)
                            end
                            includes[#includes + 1] = vim.fs.normalize(dir)
                        end
                    end
                end
            end
            metadata = {
                includes = includes,
                headers = {},
                target_paths = use_targets and target_sources(filename, root) or {},
            }
            compile_cache[compile_key] = metadata
        end
        current = {
            key = key,
            root = root,
            filename = vim.fs.normalize(filename),
            locals = locals,
            project = project,
            macros = macro_names,
            included_headers = included_headers,
            expected_type = expected_type,
            includes = metadata.includes,
            headers = metadata.headers,
            target_paths = metadata.target_paths,
        }
        cache[buf] = current
    end
    local before = (ctx.line or ""):sub(1, col)
    current.namespace = before:match("([%w_:]+)::[%w_]*$")
    current.member_access = before:match("%.%s*[%w_]*$") ~= nil or before:match("%-%>%s*[%w_]*$") ~= nil
    local prefix = before:match("([%a_][%w_]*)$") or ""
    current.index = symbols[root or ""] or {}
    current.symbol_paths = symbol_paths[root or ""] or {}
    return current, prefix, buf
end

-- Request one bounded workspace-symbol search for a prefix, asynchronously.
-- No per-completion-item LSP lookups are issued on the typing path.
local function request_symbols(buf, root, prefix)
    if not root or #prefix < 2 then
        return
    end
    local key = root .. "\0" .. prefix
    if waiting[key] then
        return
    end
    pending[buf] = key
    waiting[key] = true
    vim.defer_fn(function()
        if pending[buf] ~= key then
            waiting[key] = nil
            return
        end
        if not api.nvim_buf_is_valid(buf) then
            waiting[key] = nil
            return
        end
        local clients = vim.lsp.get_clients({ bufnr = buf, name = "clangd" })
        local client = clients[1]
        local supported = client
            and (
                vim.fn.has("nvim-0.11") == 1 and client:supports_method("workspace/symbol")
                or vim.fn.has("nvim-0.11") == 0 and client.supports_method("workspace/symbol")
            )
        if not supported then
            waiting[key] = nil
            return
        end
        local function receive(err, result)
            if err or type(result) ~= "table" then
                waiting[key] = nil
                return
            end
            local index = symbols[root] or {}
            symbols[root] = index
            local paths = symbol_paths[root] or {}
            symbol_paths[root] = paths
            for _, item in ipairs(result) do
                local uri = item.location and item.location.uri
                if uri and vim.startswith(uri, "file:") then
                    local path = vim.uri_to_fname(uri)
                    local category = within(path, root) and "project_symbols" or "external_libraries"
                    local name = item.name
                    if type(name) == "string" then
                        if paths[name] == nil then
                            paths[name] = vim.fs.normalize(path)
                        elseif paths[name] ~= vim.fs.normalize(path) then
                            paths[name] = false
                        end
                        if index[name] and index[name] ~= category then
                            index[name] = false
                        elseif index[name] == nil then
                            index[name] = category
                        end
                    end
                end
            end
        end
        if vim.fn.has("nvim-0.11") == 1 then
            client:request("workspace/symbol", { query = prefix }, receive, buf)
        else
            client.request("workspace/symbol", { query = prefix }, receive, buf)
        end
    end, 100)
end

function M.classify(item, ctx)
    local name = candidate(item)
    local scope = namespace(item, ctx)
    if item.kind == kinds.Variable and ctx.locals and ctx.locals[name] then
        return "local_variables", scope
    end
    if item.kind == kinds.Field or item.kind == kinds.Method or item.kind == kinds.Property then
        return "class_members", scope
    end
    if scope and (scope == "std" or vim.startswith(scope, "std::")) then
        return "standard_library", scope
    end
    local header = header_class(item, ctx)
    if header then
        return header, scope
    end
    if ctx.project and ctx.project[name] then
        return "project_symbols", scope
    end
    return ctx.index and ctx.index[name] or nil, scope
end

local function macro(item, ctx)
    local name = candidate(item)
    if
        ctx.macros
        and ctx.macros[name]
        and (item.kind == kinds.Constant or item.kind == kinds.Function or item.kind == kinds.Text)
    then
        return true
    end
    if type(item.data) == "table" and item.data.macro == true then
        return true
    end
    return text(item.documentation):match("#%s*define%s+([%w_]+)") == name
end

local function include_only(edit)
    local value = edit.newText or ""
    local found = false
    for _, line in ipairs(vim.split(value, "\n", { plain = true })) do
        if vim.trim(line) ~= "" then
            if line:match('^%s*#%s*include%s*[<"]') then
                found = true
            else
                return false
            end
        end
    end
    return found
end

function M.apply(items, policy, context)
    if not policy or not policy.enabled then
        return items
    end
    local result, filters, weights = {}, policy.filters or {}, policy.ranking or {}
    local dynamic = weights.mode == "adaptive"
    local adaptive_options = weights.adaptive or {}
    if
        dynamic
        and (adaptive_options.frequency ~= false or adaptive_options.recency ~= false)
        and not context.history
    then
        context.history = adaptive.history(context.root)
    end
    for _, item in ipairs(items) do
        local enabled = item.client_name == "clangd" or context.assume_clangd
        if not enabled then
            result[#result + 1] = item
        else
            local category, scope = M.classify(item, context)
            local excluded = filters.deprecated == false
                and (item.deprecated == true or type(item.tags) == "table" and vim.tbl_contains(item.tags, 1))
            excluded = excluded or (filters.macros == false and macro(item, context))
            for _, prefix in ipairs(filters.namespaces or {}) do
                if scope and (scope == prefix or vim.startswith(scope, prefix .. "::")) then
                    excluded = true
                end
            end
            if not excluded then
                local copy = vim.deepcopy(item)
                copy._orchlaunch_learning_root, copy._orchlaunch_history_key = nil, nil
                local weight = weights[category]
                local bonus = type(weight) == "number" and math.floor(weight / 10 + 0.5) or 0
                local header = item_header(item)
                if dynamic then
                    local target_member = false
                    local name = candidate(item)
                    local known_path = context.symbol_paths and context.symbol_paths[name]
                    if not known_path and context.project and context.project[name] then
                        known_path = context.filename
                    end
                    if known_path and context.target_paths then
                        target_member = context.target_paths[known_path] == true
                    end
                    if header and context.target_paths then
                        target_member = target_member or context.target_paths[header] == true
                        for _, dir in ipairs(context.includes or {}) do
                            if
                                not target_member
                                and context.target_paths[vim.fs.normalize(vim.fs.joinpath(dir, header))]
                            then
                                target_member = true
                            end
                        end
                    end
                    local signals = vim.tbl_extend("force", context, { header = header, target_member = target_member })
                    bonus = bonus + adaptive.score(item, category, signals, adaptive_options)
                    if context.root and (adaptive_options.frequency ~= false or adaptive_options.recency ~= false) then
                        copy._orchlaunch_learning_root = context.root
                        copy._orchlaunch_history_key = adaptive.key(item)
                    end
                end
                copy._orchlaunch_category = category
                copy._orchlaunch_header = header
                copy._orchlaunch_namespace = scope
                copy.score_offset = (copy.score_offset or 0) - (copy._orchlaunch_bonus or 0) + bonus
                copy._orchlaunch_bonus = bonus
                if policy.auto_include == false and type(copy.additionalTextEdits) == "table" then
                    copy.additionalTextEdits = vim.tbl_filter(function(edit)
                        return not include_only(edit)
                    end, copy.additionalTextEdits)
                end
                result[#result + 1] = copy
            end
        end
    end
    return result
end

function M.transform(ctx, items)
    local buf = ctx.bufnr or api.nvim_get_current_buf()
    if not vim.tbl_contains({ "c", "cpp", "objc", "objcpp", "cuda" }, vim.bo[buf].filetype) then
        return items
    end
    local policy = require("orchlaunch.language_engine").resolve("cpp", buf).completion
    if type(policy) ~= "table" or not policy.enabled then
        return items
    end
    local context, prefix = context_for(ctx, policy)
    context.history = nil
    request_symbols(buf, context.root, prefix)
    return M.apply(items, policy, context)
end

function M.clear()
    cache, symbols, waiting, compile_cache, pending, symbol_paths = {}, {}, {}, {}, {}, {}
end

local wrapped, registered = nil, false
local learning_installed = false
function M.attach_blink()
    local blink = package.loaded["blink.cmp"]
    local cfg = package.loaded["blink.cmp.config"]
    if not blink or not cfg or not cfg.sources then
        return false
    end
    if not wrapped or cfg.sources.transform_items ~= wrapped then
        local previous = cfg.sources.transform_items
        wrapped = function(ctx, items)
            if previous then
                items = previous(ctx, items)
            end
            return M.transform(ctx, items)
        end
        cfg.sources.transform_items = wrapped
    end
    if
        (not registered or not cfg.sources.providers.orchlaunch)
        and blink.add_source_provider
        and blink.add_filetype_source
    then
        if not cfg.sources.providers.orchlaunch then
            blink.add_source_provider("orchlaunch", { name = "OrchLaunch", module = "orchlaunch.completion.blink" })
        end
        for _, filetype in ipairs({ "json", "orchlaunch-input", "orchlaunch-dependency-path" }) do
            blink.add_filetype_source(filetype, "orchlaunch")
        end
        registered = true
    end
    if not learning_installed then
        learning_installed = true
        api.nvim_create_autocmd("User", {
            group = api.nvim_create_augroup("OrchLaunchCompletionLearning", { clear = true }),
            pattern = "BlinkCmpAccept",
            callback = function(event)
                local item = event.data and event.data.item
                if item and item.client_name == "clangd" and item._orchlaunch_learning_root then
                    adaptive.record(item._orchlaunch_learning_root, item)
                end
            end,
        })
    end
    require("orchlaunch.completion.menu").attach(cfg)
    return true
end

return M
