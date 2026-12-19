local theme = require("orchlaunch.dependencies.theme")
local M = {}
function M.open(item, submit, on_close)
    return require("orchlaunch.ui.input").open({
        label = item.label,
        value = item.value,
        kind = "path",
        resolve = item.path.resolve,
        complete = item.path.complete,
        role = "Details",
        highlight = theme.group,
        error_hl = theme.group("Broken"),
        preview_hl = theme.group("Muted"),
        help = "Clear the field to restore the default.",
        filetype = "orchlaunch-dependency-path",
        win_options = {
            wrap = false,
            winhighlight = "Normal:" .. theme.group("Details") .. ",FloatBorder:" .. theme.group("Title"),
        },
    }, submit, on_close)
end
return M
