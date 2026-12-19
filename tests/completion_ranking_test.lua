local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
package.path = here .. "/?.lua;" .. package.path
local h = require("harness")
local ranking = require("orchlaunch.completion.ranking")
local kinds = vim.lsp.protocol.CompletionItemKind
local policy = require("orchlaunch.language_engine").resolve("cpp").completion
policy.enabled = true
policy.filters = { namespaces = { "std::__detail" }, deprecated = false, macros = false }
policy.auto_include = false
local ctx = { root = "/project", locals = { local_value = true }, project = { project_fn = true },
    macros = { LOCAL_MACRO = true } }
local function item(label, kind, extra)
    return vim.tbl_extend("force", { label = label, kind = kind, client_name = "clangd" }, extra or {})
end
local edits = {
    { newText = "#include <vector>\n" },
    { newText = "using std::vector;\n" },
}
local items = {
    item("project_fn", kinds.Function),
    item("local_value", kinds.Variable),
    item("member", kinds.Field),
    item("std::vector", kinds.Class, { additionalTextEdits = edits }),
    item("dependency", kinds.Class, { documentation = "From `/usr/include/lib/header.h`" }),
    item("unknown", kinds.Variable),
    item("std::__detail::hidden", kinds.Class),
    item("obsolete", kinds.Function, { tags = { 1 } }),
    item("LOCAL_MACRO", kinds.Constant),
    item("NORMAL_CONSTANT", kinds.Constant),
    item("obsolete", kinds.Function, { client_name = "another", deprecated = true }),
}
local output = ranking.apply(items, policy, ctx)
h.check("known categories receive configured bonuses", vim.deep_equal(vim.tbl_map(function(i) return i.score_offset or 0 end, output), {10,9,8,5,3,0,0,0}), vim.inspect(output))
h.check("only include edit removed", vim.deep_equal(output[4].additionalTextEdits, {edits[2]}))
h.check("original item unmodified", #items[4].additionalTextEdits == 2)
h.check("unknown constant and other LSP remain", output[7].label == "NORMAL_CONSTANT" and output[8].client_name == "another")
h.check("bonuses do not stack", vim.deep_equal(output, ranking.apply(output, policy, ctx)))
policy.enabled = false
h.check("disabled policy returns original items", ranking.apply(items, policy, ctx) == items)

local root = h.tempdir()
h.write(root .. "/main.cpp", "int main() { int local_value = 1; return local_value; }\n")
require("orchlaunch").create_project(root)
local global = require("orchlaunch.global")
global.setup(root .. "/global")
h.write(root .. "/global/language_engine.json", '{"cpp":{"completion":{"enabled":true,"ranking":{"project_symbols":70}}}}')
h.write(root .. "/.orch/language_engine.json", '{"cpp":{"completion":{"ranking":{"local_variables":120}}}}')
require("orchlaunch.state").setup(root)
vim.cmd.edit(root .. "/main.cpp")
vim.bo.filetype = "cpp"
local buf = vim.api.nvim_get_current_buf()
local resolved = require("orchlaunch.language_engine").resolve("cpp", buf).completion
h.check("project inherits global policy and overrides one weight", resolved.enabled and resolved.ranking.project_symbols == 70 and resolved.ranking.local_variables == 120)
local other = h.tempdir()
h.write(other .. "/other.cpp", "int x;")
local other_buf = vim.fn.bufadd(other .. "/other.cpp")
local other_policy = require("orchlaunch.language_engine").resolve("cpp", other_buf).completion
h.check("unrelated buffer inherits only global policy", other_policy.enabled and other_policy.ranking.local_variables == 90)
local dep = vim.env.ORCHLAUNCH_DEPS
if dep and vim.fn.isdirectory(dep .. "/blink.cmp") == 1 then
    vim.opt.rtp:append(dep .. "/blink.cmp")
    require("blink.cmp")
    local cfg = require("blink.cmp.config")
    local called = false
    cfg.sources.transform_items = function(_, values) called = true; return values end
    h.check("attach actual blink adapter", ranking.attach_blink())
    local result = cfg.sources.transform_items({ bufnr = buf, line = "int main() {", cursor = {1, 12} }, {item("member", kinds.Field)})
    h.check("blink preserves existing transform and adds ranking", called and result[1].score_offset == 8)
    h.check("input provider registered", cfg.sources.providers.orchlaunch ~= nil)
end
h.done("completion ranking")
