local h = require("harness")
local root = h.tempdir()
vim.fn.mkdir(root .. "/bla/foo dir", "p")
h.write(root .. "/bla/file.txt", "")
local path = require("orchlaunch.completion.path")
local opts = { context = { source_dir = root, workspace = root }, kind = "directory", base = root }
h.eq("orch alias expands", require("orchlaunch.config").expand("${cmake_dir}/bla", opts.context), root .. "/bla")
h.eq("path completion preserves macro", path.complete("${cmake_dir}/bla/f", opts)[1].word, "${cmake_dir}/bla/foo dir/")
h.eq("path resolves spaces", path.resolve("${cmake_dir}/bla/foo dir", opts), root .. "/bla/foo dir")
h.eq("directory completion excludes regular file", #path.complete("${cmake_dir}/bla/file", opts), 0)
h.eq("unknown path variable is rejected", path.resolve("${bad}/foo", opts), nil)
local cmake = { context = { source_dir = root, file_dir = root }, dialect = "cmake", kind = "file", base = root }
h.eq(
    "CMake paths retain native macro",
    path.complete("${sourceDir}/bla/fi", cmake)[1].word,
    "${sourceDir}/bla/file.txt"
)
h.eq("foreign CMake macro rejected", path.resolve("${cmake_dir}/bla", cmake), nil)
opts.context.macro_aliases = { custom = "sourceDir" }
h.eq("configured alias resolves", path.resolve("${custom}/bla", opts), root .. "/bla")
local view = require("orchlaunch.ui.workspace").new({ panes = { list = { backend = "native" } } })
view:place({ list = { row = 1, col = 1, width = 25, height = 5 } })
view:start("list")
local close = view:input_field(
    { label = "Directory", value = "${cmake_dir}/bla/", kind = "directory", context = opts.context },
    function()
        return true
    end
)
local buf = vim.api.nvim_get_current_buf()
local field = require("orchlaunch.ui.input").field(buf)
h.check("completion provider exposed for input buffer", field ~= nil)
h.check("native provider exposes matching paths", #field.complete("${cmake_dir}/bla/") > 0)
close()
h.check(
    "closing input returns focus",
    vim.wait(200, function()
        return vim.api.nvim_get_current_win() == view.panes.list.win
    end)
)
view:close()
h.done("shared input completion")
