-- Compatibility adapter for dependency settings and their legacy variables.
local path = require("orchlaunch.completion.path")
local M = {}
function M.resolve(value, base, context)
    return path.resolve(value, { base = base, context = context, legacy = true })
end
function M.complete(value, base, context, filename)
    return path.complete(
        value,
        { base = base, context = context, legacy = true, kind = filename and "file" or "directory", filename = filename }
    )
end
return M
