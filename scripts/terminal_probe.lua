-- Headless probe for the CMake output window (`orchlaunch.terminal`).
--
-- Checks the parts that do not need a UI: the step really gets a pty, both
-- streams merge into the transcript, `\r` updates collapse, stdout is not
-- polluted with escape bytes, the pty stdin is live (what Terminal-mode writes
-- to), and the failure summary picks the right line.
--
-- Run:
--   NVIM_APPNAME=orch-test nvim --headless -u NONE -l scripts/terminal_probe.lua

vim.opt.rtp:append(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h"))

local options = require("orchlaunch.options")
local process = require("orchlaunch.process")
local terminal = require("orchlaunch.terminal")

local failures = 0
local function check(name, ok, detail)
    if ok then
        print("PASS  " .. name)
    else
        failures = failures + 1
        print("FAIL  " .. name .. (detail ~= nil and ("  -- " .. tostring(detail)) or ""))
    end
end

options.setup({ runner = { cmake_terminal = false } })
check("cmake_terminal = false disables the window", terminal.enabled() == false)
options.setup({ runner = { cmake_terminal = true } })
check("cmake_terminal = true forces it", terminal.enabled() == true)
options.setup({})

local sh = vim.fn.exepath("sh")
if sh == "" then
    print("SKIP  no `sh` in PATH")
else
    local result = terminal.run({
        program = sh,
        args = {
            "-c",
            "printf 'step 1\\rstep 2\\n'; "
                .. "printf 'CMake Error at CMakeLists.txt:2 (message):\\n  boom\\n' 1>&2; "
                .. "exit 3",
        },
    }, "probe")

    check("the step ran in a terminal", result ~= nil, "terminal.run returned nil")
    check("the exit code survives the pty", result and result.code == 3, result and result.code)
    check("both streams are one transcript", result and result.stderr == "")
    check("stdout carries the output", result and result.stdout:find("step 2", 1, true) ~= nil)
    check("progress updates collapse", result and result.stdout:find("step 1", 1, true) == nil)
    check("no escape bytes leak into the text", result and result.stdout:find("\27", 1, true) == nil)
    check("stderr text is in the transcript", result and result.stdout:find("boom", 1, true) ~= nil)

    local buf = terminal.buffer()
    check("the transcript has its own buffer", buf ~= nil)
    check("the buffer is a terminal", buf ~= nil and vim.bo[buf].buftype == "terminal", buf and vim.bo[buf].buftype)
    check("the window shows it", buf ~= nil and vim.fn.bufwinid(buf) ~= -1)

    -- The pty stdin is live: this is exactly what Terminal-mode (`i`) writes to.
    local interactive
    local handle = terminal.start({
        program = sh,
        args = { "-c", "read -r line; printf 'got:%s\\n' \"$line\"; exit 7" },
    }, "stdin probe", function(value)
        interactive = value
    end)
    check("an interactive step starts", handle ~= nil)
    if handle then
        vim.api.nvim_chan_send(handle.channel, "hello from nvim\n")
        vim.wait(5000, function()
            return interactive ~= nil
        end, 20)
        check("stdin reaches the program", interactive and interactive.stdout:find("got:hello from nvim", 1, true) ~= nil)
        check("its exit code is reported", interactive and interactive.code == 7, interactive and interactive.code)
    end

    check(
        "the summary is the CMake Error body",
        process.summary({
            stdout = "-- Configuring incomplete, errors occurred!\n"
                .. "CMake Error at CMakeLists.txt:2 (message):\n  boom from cmake\n",
        }) == "boom from cmake"
    )
end

print(failures == 0 and "\nALL PASS: terminal probe" or ("\n" .. failures .. " FAILURE(S)"))
if failures > 0 then
    os.exit(1)
end
