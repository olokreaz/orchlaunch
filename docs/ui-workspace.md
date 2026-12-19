# Shared UI primitives

The dependency manager is a multi-pane workspace composed of optional
`nui.popup` windows, with native Neovim floats when NUI is unavailable. The
package-specific code owns its model, layout and actions. Two shared modules
provide window creation, styled rows, focus, dialogs and cleanup.

## Workspace

```lua
local Workspace = require("orchlaunch.ui.workspace")
local Surface = require("orchlaunch.ui.surface")

local view = Workspace.new({
    panes = {
        list = { role = "Normal" },
        details = { role = "Normal" },
    },
    can_leave = function()
        return true -- replace with a check for unsaved work or running jobs
    end,
})

view:place({
    list = { row = 2, col = 2, width = 32, height = 12 },
    details = { row = 2, col = 34, width = 44, height = 12 },
})
view:draw("list", {
    Surface.line("Projects", "Title"),
    { Surface.span("Engine", "Normal"), Surface.span("  Ready", "DiagnosticOk") },
}, 2)
view:draw("details", { Surface.line("Project details", "Title") })
view:map("list", "n", "<Tab>", function() view:focus("details") end)
view:map("details", "n", "<Tab>", function() view:focus("list") end)
view:map("list", "n", "q", function() view:close() end)
view:map("details", "n", "q", function() view:close() end)
view:start("list")
```

Use `require("orchlaunch.ui.layout").viewport()` for the usable editor rectangle
and `split(box, "horizontal" | "vertical", tracks)` to divide it into fixed-size
or weighted tracks. For example, `{ 24, { weight = 2 }, { weight = 1 } }` allocates
a 24-column navigation rail followed by two weighted content panels. The
Conan/vcpkg layout uses these helpers for its wide and narrow arrangements.

Call `place()` again to update geometry. A missing pane in the layout is
hidden, retaining its buffer so it can be shown again. `focus(name)` switches
between focusable panes. The workspace closes when focus moves outside its
windows, keeping the newly selected editor window focused. `can_leave()` can
return false to restore focus to the last pane during unsaved edits or active
jobs. Explicit `close()` restores the original editor window.

Use `view:input(opts, callback)` and `view:select(items, opts, callback)` for
child prompts. These temporarily suspend the workspace focus guard and
restore its focus when the prompt finishes. For a custom modal, call
`local release = view:hold_focus()` before opening it and `release()` when it
closes. `release(false)` lets the usual focus-loss policy run after dismissal.

## Surface

`Surface.create(opts)` creates a single floating buffer. Options include
`role`, `highlight(role)` for theme mapping, `focusable`, `editable`,
`filetype`, `border`, `title`, `footer`, `zindex`, `win_options`, and
`backend = "native"` to force the native backend. Methods `place`, `draw`,
`map`, and `close` are also available directly on individual surfaces.

`Surface.span`, `line`, `clip`, `pad` and `wrap` provide styled row and text
layout helpers using display widths. `draw` highlights a selected row and
individual spans with extmarks. The caller owns selection and domain state.

The Conan/vcpkg workspace uses the shared modules with its dependency theme.
Tab navigation and search remain inside the workspace. Leaving the workspace
closes it when there is no staged work or running package-manager command;
otherwise it restores focus to keep the draft or operation available.

## Input fields and completion

`view:input_field(options, callback)` opens the shared input surface and
restores workspace focus on dismissal. `kind` accepts `directory`, `file`,
`path`, `boolean`, `number`, `json` or a text field with `choices`. The callback
receives the raw text and resolved value. Returning `false, message` keeps the
field open. Path options include `context`, `base`, `dialect` (`orch` or
`cmake`) and `completion = { enabled = true, auto = false, providers =
{ "macros", "paths" }, variables = { sdk_dir = "sourceDir" } }`. The default
native menu works by Tab or Ctrl-Space. Set `completion.backend = "blink"`
when the OrchLaunch provider is configured in blink.cmp.
