local h = require("harness")
local api = vim.api
local root = h.tempdir()
h.write(root .. "/conanfile.txt", "[requires]\nfmt/11.0.2\nzlib/1.3.2\nopenssl/3.5.0\n")
vim.cmd.cd(root)
local backend, document = require("orchlaunch.dependencies.backends.conan").open()
backend.executable = nil
local model = require("orchlaunch.dependencies.model").new(backend, document)
local workspace = require("orchlaunch.dependencies.workspace").open(model, function() end)

local function press(mode, key)
    local buf = api.nvim_get_current_buf()
    for _, mapping in ipairs(api.nvim_buf_get_keymap(buf, mode)) do
        if mapping.lhs == key then
            mapping.callback()
            vim.wait(40)
            return
        end
    end
    error("No mapping for " .. key)
end

local dep = vim.env.ORCHLAUNCH_DEPS
local blink_config
if dep and vim.fn.isdirectory(dep .. "/blink.cmp") == 1 then
    vim.opt.rtp:append(dep .. "/blink.cmp")
    blink_config = require("blink.cmp.config")
end

press("n", "/")
local search = api.nvim_get_current_buf()
h.eq("search opens its dedicated buffer", vim.bo[search].filetype, "orchlaunch-dependency-search")
h.eq("Blink completion disabled for search buffer", vim.b[search].completion, false)
h.eq("native completion sources disabled", vim.bo[search].complete, "")
if vim.fn.exists("+autocomplete") == 1 then
    h.eq("native automatic completion disabled", vim.bo[search].autocomplete, false)
end
if blink_config then
    h.eq("actual Blink config rejects search buffer", blink_config.enabled(), false)
end

api.nvim_buf_set_lines(search, 0, -1, false, { "fmt" })
api.nvim_exec_autocmds("TextChangedI", { buffer = search })
h.eq("typing filters the list live", model.query, "fmt")
h.eq("live filter matches selected package", model:rows()[1].name, "fmt")
press("i", "<CR>")
h.eq("Enter keeps the search", model.query, "fmt")
h.eq("Enter returns focus to package list", vim.bo.filetype, "orchlaunch-dependencies")

press("n", "/")
h.eq("existing filter shown when reopening search", api.nvim_buf_get_lines(search, 0, -1, false)[1], "fmt")
-- Simulate leaving immediately after editing, before TextChangedI fires.
api.nvim_buf_set_lines(search, 0, -1, false, { "openssl" })
press("i", "<Esc>")
h.eq("Esc retains the newly typed search", model.query, "openssl")
h.eq("Esc keeps the updated package results", model:rows()[1].name, "openssl")
h.eq("Esc returns focus to the list", vim.bo.filetype, "orchlaunch-dependencies")

press("n", "/")
api.nvim_buf_set_lines(search, 0, -1, false, { "" })
press("i", "<CR>")
h.eq("explicitly clearing search removes filter", model.query, "")
h.eq("all dependencies are visible again", #model:rows(), 3)
workspace.close()
h.done("dependency search without completion")
