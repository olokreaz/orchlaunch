local M = {}
local opened = {}
local adapters = {
    conan = "orchlaunch.dependencies.backends.conan",
    vcpkg = "orchlaunch.dependencies.backends.vcpkg",
}

function M.open(manager)
    local options = require("orchlaunch.options").get()
    manager = manager or (options.conan and "conan" or "vcpkg")
    if not options[manager] or not adapters[manager] then
        return nil
    end
    if opened[manager] then
        opened[manager].focus()
        return opened[manager]
    end
    for _, workspace in pairs(opened) do
        if not workspace.leave() then return nil end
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
