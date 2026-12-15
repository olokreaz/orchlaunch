local M = {}
local opened = {}
local adapters = { vcpkg = "orchlaunch.dependencies.backends.vcpkg" }

function M.open(manager)
    if not require("orchlaunch.options").get()[manager] or not adapters[manager] then
        return nil
    end
    if opened[manager] then
        opened[manager].focus()
        return opened[manager]
    end
    local backend, document, err = require(adapters[manager]).open()
    local session = require("orchlaunch.dependencies.model").new(backend, document, err)
    opened[manager] = require("orchlaunch.dependencies.workspace").open(session, function()
        opened[manager] = nil
    end)
    return opened[manager]
end

function M.close(manager)
    if opened[manager] then opened[manager].close() end
end

return M
