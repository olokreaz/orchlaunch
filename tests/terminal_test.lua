-- Terminal execution of CMake steps and the short failure summaries built on
-- top of it: a step the user watches runs in a real pty, and a failed step
-- reports one readable line instead of pasting the whole log into a toast.

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
package.path = here .. "/?.lua;" .. package.path
local h = require("harness")

local options = require("orchlaunch.options")
local process = require("orchlaunch.process")
local terminal = require("orchlaunch.terminal")

-- 1. option handling ---------------------------------------------------------
options.setup({ runner = { cmake_terminal = false } })
h.eq("false disables the terminal", terminal.enabled(), false)

options.setup({ runner = { cmake_terminal = true } })
h.eq("true forces the terminal", terminal.enabled(), true)

options.setup({})
h.eq("auto follows the UI", terminal.enabled(), terminal.available())
h.eq("headless has no UI to stream into", terminal.available(), #vim.api.nvim_list_uis() > 0)

local messages = {}
local real_notify = vim.notify
vim.notify = function(msg)
    messages[#messages + 1] = msg
end
options.setup({ runner = { cmake_terminal = "sometimes" } })
h.eq("an unknown setting falls back to auto", options.get().runner.cmake_terminal, "auto")
h.check(
    "an unknown setting warns",
    #messages == 1 and messages[1]:find("cmake_terminal", 1, true) ~= nil,
    vim.inspect(messages)
)
vim.notify = real_notify

-- 2. a real pty run ----------------------------------------------------------
local sh = vim.fn.exepath("sh") ~= "" and "sh" or nil
if sh then
    options.setup({ runner = { cmake_terminal = true } })

    local result = terminal.run({
        program = sh,
        args = {
            "-c",
            "printf 'step 1\\rstep 2\\n'; "
                .. "printf 'CMake Error at CMakeLists.txt:2 (message):\\n  boom\\n' 1>&2; "
                .. "exit 3",
        },
    }, "probe")

    h.check("the terminal step ran", result ~= nil, "terminal.run returned nil")
    h.eq("the exit code is preserved", result and result.code, 3)
    h.eq("a pty merges both streams", result and result.stderr, "")
    h.check("stdout carries the transcript", result and result.stdout:find("step 2", 1, true) ~= nil, result and result.stdout)
    h.check("progress updates collapse", result and result.stdout:find("step 1", 1, true) == nil, result and result.stdout)
    h.check("no raw escape bytes leak", result and result.stdout:find("\27", 1, true) == nil)
    h.check("stderr text is in the transcript", result and result.stdout:find("boom", 1, true) ~= nil, result and result.stdout)

    local buf = terminal.buffer()
    h.check("the transcript is kept in a buffer", buf ~= nil and vim.api.nvim_buf_is_valid(buf))
    h.check("focus reopens the output", terminal.focus() ~= nil)

    -- the shared tool window (CLion's Build panel) --------------------------
    local win = terminal.window()
    h.check("the tool window is open", win ~= nil)
    h.check("a step does not steal the focus", win ~= nil and vim.api.nvim_get_current_win() ~= win)
    h.eq("the output is shown in that window", win and vim.api.nvim_win_get_buf(win), terminal.buffer())
    h.contains("the header names the step", win and vim.wo[win].winbar or "", "CMake: probe")
    h.contains("the header lists the keys", win and vim.wo[win].winbar or "", "R rerun")
    local function mapped(lhs)
        for _, entry in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
            if entry.lhs == lhs then
                return true
            end
        end
        return false
    end
    h.check("R reruns the step", mapped("R"))
    h.check("q closes the window", mapped("q"))
    h.check("o opens the quickfix list", mapped("o"))

    -- a second step reuses the same window and keeps the old transcript
    local first_win = terminal.window()
    local second = terminal.run({ program = sh, args = { "-c", "echo second step; exit 0" } }, "build")
    h.eq("the second step succeeded", second and second.code, 0)
    h.eq("the tool window is reused", terminal.window(), first_win)
    local transcripts = terminal.transcripts()
    h.check("both transcripts are kept", #transcripts >= 2, #transcripts)
    h.eq("the newest transcript is shown", terminal.window() and vim.api.nvim_win_get_buf(terminal.window()), terminal.buffer())
    local older = table.concat(vim.api.nvim_buf_get_lines(transcripts[#transcripts - 1], 0, -1, false), "\n")
    h.contains("the previous step stays scrollable", older, "boom")

    -- rerun / stop / toggle -------------------------------------------------
    local reruns = 0
    terminal.set_rerun(function()
        reruns = reruns + 1
    end)
    h.check("there is something to rerun", terminal.rerun())
    h.eq("rerun delegates to the runner", reruns, 1)

    local sleeping = terminal.start({ program = sh, args = { "-c", "echo started; sleep 30" } }, "stop probe")
    h.check("a long step can be started", sleeping ~= nil)
    h.check("stop kills the running step", terminal.stop())
    h.check(
        "the step ends after stop",
        vim.wait(5000, function()
            return terminal.stop() == false
        end, 50)
    )

    h.eq("toggle hides the window", terminal.toggle(), false)
    h.eq("the window is gone", terminal.window(), nil)
    h.eq("toggle reopens it", terminal.toggle(), true)
    h.check("the transcript survives the toggle", terminal.buffer() ~= nil)

    -- auto-scroll while the user is elsewhere -------------------------------
    local long = terminal.run({
        program = sh,
        args = { "-c", "for i in $(seq 1 200); do echo line-$i; done" },
    }, "scroll probe")
    h.eq("the long step succeeded", long and long.code, 0)
    local scroll_win = terminal.window()
    local view = scroll_win and vim.api.nvim_win_call(scroll_win, function()
        return { top = vim.fn.line("w0") }
    end) or { top = 1 }
    h.check("the view followed the output tail", view.top > 1, vim.inspect(view))

    local missing = terminal.run({ program = "/nonexistent/orchlaunch-probe", args = {} }, "missing")
    h.eq("an unstartable program reports nil for the fallback", missing, nil)
else
    print("SKIP  no `sh` in PATH")
end

-- 3. failure summaries -------------------------------------------------------
h.eq(
    "the CMake Error body is the summary",
    process.summary({
        stdout = "-- Configuring incomplete, errors occurred!\n"
            .. "CMake Error at CMakeLists.txt:2 (message):\n  boom from cmake\n",
    }),
    "boom from cmake"
)
h.eq(
    "a one-line CMake Error is its own summary",
    process.summary({ stderr = "CMake Error: CMake was unable to find a build program corresponding to \"Ninja\".\n" }),
    "CMake Error: CMake was unable to find a build program corresponding to \"Ninja\"."
)
h.eq("no CMake Error falls back to the last line", process.summary({ stderr = "line one\nline two\n" }), "line two")
h.eq("status chatter is not a summary", process.summary({ stdout = "-- Configuring incomplete, errors occurred!\n" }), "")
h.eq("an empty result has no summary", process.summary(nil), "")
h.eq("a long line is truncated", #process.summary({ stdout = string.rep("x", 400) }), 300)
h.eq("combined keeps a captured stream", process.combined({ stdout = "out", stderr = "err" }), "out\nerr")
h.eq("combined tolerates a terminal result", process.combined({ stdout = "merged", stderr = "" }), "merged")

-- 4. a failing configure reports one line ------------------------------------
h.require_tool("cmake")
h.require_tool("ninja")

local root = h.tempdir()
h.write(root .. "/CMakeLists.txt", [[
cmake_minimum_required(VERSION 3.15)
project(probe C)
message(FATAL_ERROR "boom from cmake")
]])

local orch = require("orchlaunch")
local state = require("orchlaunch.state")
local config = require("orchlaunch.config")
local runner = require("orchlaunch.runner")

orch.create_project(root)
state.add_toolchain(config.toolchain({
    name = "Gcc", type = "system", cmake = "cmake", c = "gcc", cxx = "g++", debugger = "gdb",
}))
state.set_cmake_settings(config.cmake_settings({
    toolchain = "Gcc", generator = "Ninja", build_type = "Debug",
}))

local function capture_configure(in_terminal)
    options.setup({ runner = { cmake_terminal = in_terminal } })
    local seen = {}
    vim.notify = function(msg, level)
        seen[#seen + 1] = { msg = msg, level = level }
    end
    local ok = runner.configure()
    vim.notify = real_notify
    return ok, seen
end

local ok, seen = capture_configure(true)
h.eq("a failing configure returns false", ok, false)
local failure
for _, entry in ipairs(seen) do
    if entry.msg:find("CMake configure failed", 1, true) then
        failure = entry
    end
end
h.check("the failure is reported", failure ~= nil, vim.inspect(seen))
h.contains("the reason is named", failure and failure.msg, "boom from cmake")
h.contains("the notification points at the transcript", failure and failure.msg, terminal.HINT)
h.check("the notification stays short", failure ~= nil and #failure.msg < 400, failure and #failure.msg)
h.check("no pasted transcript", failure ~= nil and failure.msg:find("-- The C compiler", 1, true) == nil)

local transcript = terminal.buffer() and table.concat(vim.api.nvim_buf_get_lines(terminal.buffer(), 0, -1, false), "\n") or ""
h.contains("the whole log stays in the terminal", transcript, "boom from cmake")
h.check("the quickfix got the configure output", vim.fn.getqflist({ title = 1 }).title:find("OrchLaunch", 1, true) ~= nil)

local ok_captured, seen_captured = capture_configure(false)
h.eq("the captured path fails too", ok_captured, false)
local captured_failure
for _, entry in ipairs(seen_captured) do
    if entry.msg:find("CMake configure failed", 1, true) then
        captured_failure = entry
    end
end
h.contains("the captured path names the reason", captured_failure and captured_failure.msg, "boom from cmake")
h.check(
    "the captured path does not claim a terminal",
    captured_failure ~= nil and captured_failure.msg:find(terminal.HINT, 1, true) == nil,
    captured_failure and captured_failure.msg
)

h.done("terminal CMake steps and failure summaries")
