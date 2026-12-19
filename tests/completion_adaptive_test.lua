local h = require("harness")
local ranking = require("orchlaunch.completion.ranking")
local adaptive = require("orchlaunch.completion.adaptive")
local menu = require("orchlaunch.completion.menu")
local engine = require("orchlaunch.language_engine")
local kinds = vim.lsp.protocol.CompletionItemKind
local root = h.tempdir()
local function item(label, kind, detail)
    return {
        label = label,
        kind = kind,
        detail = detail,
        client_name = "clangd",
        source_id = "lsp",
        source_name = "LSP",
    }
end

local member = item("field", kinds.Field, "int")
local local_value = item("local_value", kinds.Variable, "float")
local policy = engine.resolve("cpp").completion
policy.enabled = true
policy.ranking.mode = "adaptive"
local context = { root = root, member_access = true, expected_type = "int", locals = { local_value = true } }
local result = ranking.apply({ member, local_value }, policy, context)
h.check("member context and matching type outrank unrelated local", result[1].score_offset > result[2].score_offset)
h.check("adaptive bonus is bounded", result[1].score_offset < 50)
local static = vim.deepcopy(policy)
static.ranking.mode = "static"
h.eq("static mode preserves configured weights", ranking.apply({ member }, static, context)[1].score_offset, 8)
local signals = policy.ranking.adaptive
signals.context, signals.type_matching = false, false
h.eq("signals are independently configurable", ranking.apply({ member }, policy, context)[1].score_offset, 8)
signals.context, signals.type_matching = true, true

local known = item("project_fn", kinds.Function, "int")
known.documentation = "From `/project/include/foo.h`"
local target_context = {
    root = "/project",
    target_paths = { ["/project/include/foo.h"] = true },
    included_headers = { ["/project/include/foo.h"] = true },
    history = {},
}
h.eq("target and included header receive bonuses", ranking.apply({ known }, policy, target_context)[1].score_offset, 21)
signals.active_target = false
h.eq("target preference can be disabled", ranking.apply({ known }, policy, target_context)[1].score_offset, 13)
signals.active_target = true

local history_item = item("learned", kinds.Variable, "int")
adaptive.record(root, history_item)
adaptive.record(root, history_item)
local learned = adaptive.history(root)
h.eq("accepted symbol persisted twice", learned[adaptive.key(history_item)].count, 2)
h.check("history is scoped by project", next(adaptive.history(h.tempdir())) == nil)
local recent = adaptive.score(history_item, nil, { history = learned, now = os.time() }, signals)
local older = adaptive.score(history_item, nil, { history = learned, now = os.time() + 30 * 86400 }, signals)
h.check("recent usage decays over time", recent > older)
signals.frequency, signals.recency = false, false
h.eq("history bonuses can be disabled", adaptive.score(history_item, nil, { history = learned }, signals), 0)

h.eq("minimum width is a quarter", ({ menu.widths(policy.menu, 120) })[1], 30)
h.eq("width scales with the editing window", ({ menu.widths(policy.menu, 200) })[1], 50)
h.eq(
    "maximum is capped by available space",
    ({ menu.widths({ width_percent = 100, max_width_percent = 100 }, 20) })[2],
    16
)

local dep = vim.env.ORCHLAUNCH_DEPS
if dep and vim.fn.isdirectory(dep .. "/blink.cmp") == 1 then
    vim.opt.rtp:append(dep .. "/blink.cmp")
    local global = require("orchlaunch.global")
    global.setup(root .. "/global")
    h.write(root .. "/main.cpp", "int main() { return 0; }\n")
    h.write(
        root .. "/CMakeLists.txt",
        "cmake_minimum_required(VERSION 3.15)\nproject(adaptive CXX)\nadd_executable(app main.cpp helper.h)\n"
    )
    h.write(root .. "/helper.h", "int helper();\n")
    require("orchlaunch").create_project(root)
    local state, config = require("orchlaunch.state"), require("orchlaunch.config")
    h.require_tool("cmake")
    h.require_tool("ninja")
    state.add_toolchain(
        config.toolchain({ name = "Gcc", type = "system", cmake = "cmake", c = "gcc", cxx = "g++", debugger = "gdb" })
    )
    state.add_cmake_profile(config.cmake_settings({ name = "Debug", toolchain = "Gcc", generator = "Ninja" }))
    state.save()
    local cmake = require("orchlaunch.cmake")
    local targets = cmake.load_targets()
    local target = cmake.target("app")
    h.check("real CMake target records source files", targets and target and target.source_files[root .. "/main.cpp"])
    h.check("real CMake target records declared headers", target and target.source_files[root .. "/helper.h"])
    h.write(global.path("language_engine"), '{"cpp":{"completion":{"enabled":true,"ranking":{"mode":"adaptive"}}}}')
    vim.cmd.edit(root .. "/main.cpp")
    vim.bo.filetype = "cpp"
    local buf = vim.api.nvim_get_current_buf()
    require("blink.cmp")
    local cfg = require("blink.cmp.config")
    require("blink.cmp.highlights").setup()
    ranking.attach_blink()
    local context_blink = {
        bufnr = buf,
        line = "int main()",
        cursor = { 1, 0 },
        id = 1,
        timestamp = vim.uv.now(),
        get_line = function()
            return "int main()"
        end,
        get_cursor = function()
            return { 1, 0 }
        end,
        bounds = { start_col = 1, end_col = 1, length = 0 },
    }
    local declared = item("helper", kinds.Function, "int")
    declared.documentation = "From `" .. root .. "/helper.h`"
    local target_item = cfg.sources.transform_items(context_blink, { declared })[1]
    h.check(
        "real CMake target boosts completion with known header",
        target_item.score_offset >= 18,
        target_item.score_offset
    )
    local items = cfg.sources.transform_items(context_blink, { member })
    local selected = items[1]
    h.check("actual Blink transform marks accepted item for learning", selected._orchlaunch_learning_root == root)
    vim.api.nvim_exec_autocmds("User", { pattern = "BlinkCmpAccept", data = { item = selected } })
    h.eq("Blink accept event records selection", adaptive.history(root)[adaptive.key(selected)].count, 1)
    local blink_menu = require("blink.cmp.completion.windows.menu")
    local source_win = vim.api.nvim_get_current_win()
    vim.cmd("vnew")
    local other_win = vim.api.nvim_get_current_win()
    vim.api.nvim_set_current_win(source_win)
    vim.api.nvim_win_set_width(source_win, 40)
    blink_menu.open_with_items(context_blink, items)
    h.check("actual completion menu opens", blink_menu.win:is_open())
    local narrow_width = vim.api.nvim_win_get_width(blink_menu.win:get_win())
    local min = ({ menu.widths(policy.menu, vim.api.nvim_win_get_width(source_win)) })[1]
    h.check("actual menu honors quarter-width minimum", narrow_width >= min, narrow_width)
    vim.api.nvim_win_close(other_win, true)
    vim.api.nvim_exec_autocmds("WinResized", { modeline = false })
    local wide_width = vim.api.nvim_win_get_width(blink_menu.win:get_win())
    h.check(
        "actual menu expands when editor gets wider",
        wide_width > narrow_width,
        vim.inspect({ narrow_width, wide_width })
    )
    local lines = vim.api.nvim_buf_get_lines(blink_menu.win:get_buf(), 0, -1, false)
    h.contains("actual popup displays type", lines[1], "int")
    h.contains("actual popup displays additional kind", lines[1], "Field")
    blink_menu.close()
    local parser_root = vim.fs.joinpath(vim.fs.dirname(dep), "site")
    if vim.fn.filereadable(parser_root .. "/parser/cpp.so") == 1 then
        vim.opt.rtp:append(parser_root)
        local line = "int main() { int value = candidate; return 0; }"
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, { line })
        local col = assert(line:find("candidate", 1, true)) + #"candidate" - 1
        local typed = ranking.transform({ bufnr = buf, line = line, cursor = { 1, col } }, {
            item("candidate", kinds.Function, "int"),
            item("candidate", kinds.Function, "float"),
        })
        h.check(
            "Tree-sitter initializer type boosts a matching completion",
            typed[1].score_offset > typed[2].score_offset,
            vim.inspect(typed)
        )
    end
    vim.bo.filetype = "lua"
    local columns = cfg.completion.menu.draw.columns(context_blink)
    h.check("other language keeps user menu", not vim.tbl_contains(columns[#columns], "orchlaunch_info"))
end
h.done("adaptive completion and responsive menu")
