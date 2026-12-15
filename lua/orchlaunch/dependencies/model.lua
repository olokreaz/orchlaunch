-- Shared session state. Adapters return package rows, details, and declarative
-- change/setting actions. Only the adapter knows the manifest format.
local M = {}
M.__index = M

function M.new(backend, document, error_message)
    return setmetatable({
        backend = backend,
        original = document,
        draft = vim.deepcopy(document),
        catalogue = {},
        loading = true,
        section = "dependencies",
        focus = "list",
        query = "",
        selection = 1,
        changes = {},
        marks = {},
        log = {},
        tail = "",
        error = error_message,
    }, M)
end

function M:load(refresh, redraw)
    self.loading = true
    local revision = (self.load_revision or 0) + 1
    self.load_revision = revision
    self.backend:catalogue(function(index, warning)
        if self.load_revision ~= revision then return end
        self.catalogue = index or {}
        self.loading = false
        self.catalogue_warning = warning
        self.row_cache = nil
        redraw()
    end, refresh)
end

function M:rows()
    if not self.draft then return {} end
    local cache = self.row_cache
    if cache and cache.section == self.section and cache.query == self.query then
        return cache.rows
    end
    local rows = self.backend:rows(self.draft, self.catalogue, self.section, self.query)
    if #self.changes > 0 then
        local changed, removed = self.backend:pending(self.original, self.draft)
        for _, row in ipairs(rows) do row.pending = changed[row.identity or row.name] or false end
        if self.section == "dependencies" and next(removed) then
            for _, row in ipairs(self.backend:rows(self.original, self.catalogue, self.section, self.query)) do
                if removed[row.identity or row.name] then
                    row.key = "removed:" .. row.key
                    row.pending, row.removed = true, true
                    row.upgrade = nil
                    rows[#rows + 1] = row
                end
            end
        end
    end
    self.row_cache = { rows = rows, section = self.section, query = self.query }
    return rows
end

function M:upgrades()
    if not self.draft then return {} end
    local changes = {}
    local rows = self.backend:rows(self.draft, self.catalogue, "dependencies", "")
    for _, row in ipairs(rows) do
        if row.upgrade then changes[#changes + 1] = row.upgrade end
    end
    return changes
end

function M:stage(changes)
    if not self.draft or self.job then return false end
    local draft = vim.deepcopy(self.draft)
    for _, change in ipairs(changes) do
        local ok, err = self.backend:edit(draft, change)
        if not ok then
            self.error = err or "Could not stage the change"
            return false
        end
    end
    if vim.deep_equal(self.draft, draft) then
        self.error = nil
        return true
    end
    self.draft = draft
    self.marks = {}
    vim.list_extend(self.changes, changes)
    local has_intents = self.backend.has_intents and self.backend:has_intents(draft)
    if vim.deep_equal(self.original.data, draft.data) and not has_intents then self.changes = {} end
    self.row_cache = nil
    self.error = nil
    return true
end

function M:discard()
    self.draft = vim.deepcopy(self.original)
    self.changes = {}
    self.marks = {}
    self.row_cache = nil
    self.error = nil
end

function M:apply()
    if #self.changes == 0 or self.job then return false end
    local ok, err = self.backend:apply(self.draft)
    if not ok then
        self.error = err or "Could not write the manifest"
        return false
    end
    self.original = vim.deepcopy(self.draft)
    self:discard()
    self.graph = nil
    return true
end

function M:append(chunk)
    local lines = vim.split(self.tail .. chunk:gsub("\r\n", "\n"):gsub("\r", "\n"), "\n", { plain = true })
    self.tail = table.remove(lines) or ""
    vim.list_extend(self.log, lines)
    if #self.log > 2000 then
        self.log = vim.list_slice(self.log, #self.log - 1499)
    end
end

function M:run(operation, redraw, context)
    local needs_manifest = self.backend.requires_manifest and self.backend:requires_manifest(operation)
        or operation == "install" or operation == "graph"
    if self.job or (needs_manifest and (not self.original or not self.original.exists)) then return false end
    self.operation, self.error, self.progress = operation, nil, nil
    self.log, self.tail = {}, ""
    local output = {}
    local scheduled = false
    local function flush()
        scheduled = false
        self:append(table.concat(output))
        output = {}
    end
    local function on_output(chunk, progress)
        output[#output + 1] = chunk
        if progress then self.progress = progress end
        if not scheduled then
            scheduled = true
            vim.schedule(function()
                if scheduled then
                    flush()
                    redraw()
                end
            end)
        end
    end
    local job, err = self.backend:run(operation, on_output, function(ok, result)
        flush()
        self.job, self.operation, self.progress = nil, nil, nil
        self.row_cache = nil
        if not ok then
            self.error = result or "The package manager failed"
            self.last_result = "failed"
        elseif operation == "graph" then
            self.graph = result
            self.last_result = "resolved"
        elseif operation == "update_checkout" then
            self.last_result = "updated"
            self:load(true, redraw)
        elseif operation == "inspect" then
            self.last_result = "inspected"
        elseif operation == "install" then
            self.last_result = "installed"
        else
            self.last_result = "configured"
            self.graph = nil
            self:load(true, redraw)
        end
        redraw()
    end, context)
    if not job then
        self.operation = nil
        self.error = err or "Could not start the package manager"
        return false
    end
    self.job = job
    return true
end

return M
