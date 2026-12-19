-- Dependency workspace styling for the shared floating surface primitives.
local surface = require("orchlaunch.ui.surface")
local theme = require("orchlaunch.dependencies.theme")
local M = vim.tbl_extend("force", {}, surface)

function M.create(role, focusable, editable)
    return surface.create({
        role = role,
        focusable = focusable,
        editable = editable,
        highlight = theme.group,
        filetype = editable and "orchlaunch-dependency-search" or "orchlaunch-dependencies",
    })
end

return M
