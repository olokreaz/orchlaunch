local config = require("orchlaunch.config")
local path_input = require("orchlaunch.dependencies.path")
local M = {}

local filenames = { "conanfile.txt", "conanfile.py" }
local default_output = "${conanfiledir}/build/conan"

local function nearest(name, start, stop)
    return vim.fs.find(name, { path = start, stop = stop, upward = true, type = "file" })[1]
end

local function is_directory(path)
    local stat = vim.uv.fs_stat(path)
    return stat and stat.type == "directory"
end

local function recipe_in(directory)
    for _, name in ipairs(filenames) do
        local path = vim.fs.joinpath(directory, name)
        local stat = vim.uv.fs_stat(path)
        if stat and stat.type == "file" then return path end
    end
    return vim.fs.joinpath(directory, filenames[1])
end

function M.project()
    local state = require("orchlaunch.state")
    local cwd = vim.fn.getcwd()
    local root, orch = require("orchlaunch.project").locate(cwd)
    local standalone = not root and nearest(".orch-conan.json", cwd)
    local loaded = root and state.is_loaded() and state.root() == root
    local configured = loaded and state.cmake_source_dir_raw()
    local cmake = nearest("CMakeLists.txt", cwd)
    local conan
    for _, name in ipairs(filenames) do
        local candidate = nearest(name, cwd, root and vim.fs.dirname(root) or nil)
        if candidate and (not conan or #vim.fs.dirname(candidate) > #vim.fs.dirname(conan)) then conan = candidate end
    end
    local source = (loaded and state.cmake_source_dir()) or (cmake and vim.fs.dirname(cmake)) or root or cwd
    if not configured or configured == "" then
        source = (cmake and vim.fs.dirname(cmake)) or source
    end
    local directory = conan and vim.fs.dirname(conan) or source
    if configured and configured ~= "" then directory = source end
    if not is_directory(directory) then directory = root or cwd end

    local workspace = root or (standalone and vim.fs.dirname(standalone)) or (cmake and source) or directory
    local settings_file = orch and vim.fs.joinpath(orch, "conan.json") or vim.fs.joinpath(workspace, ".orch-conan.json")
    return {
        settings_file = settings_file,
        workspace = workspace,
        orch_dir = orch,
        source_dir = source,
        build_dir = loaded and require("orchlaunch.cmake").binary_dir() or vim.fs.joinpath(source, "build"),
        default_manifest = recipe_in(directory),
    }
end

function M.manifest(value, project)
    if value == "" then return project.default_manifest end
    local path, err = path_input.resolve(value, project.workspace, project)
    if not path then return nil, err end
    if is_directory(path) then path = recipe_in(path) end
    if not vim.tbl_contains(filenames, vim.fs.basename(path)) then return nil, "Choose conanfile.txt, conanfile.py or their directory" end
    if not is_directory(vim.fs.dirname(path)) then return nil, "The manifest directory does not exist" end
    local stat = vim.uv.fs_stat(path)
    if stat and stat.type ~= "file" then return nil, "Choose a regular Conan recipe file" end
    return path
end

function M.output(value, project, manifest_path)
    local directory = vim.fs.dirname(manifest_path)
    local context = vim.tbl_extend("force", project, { conanfiledir = directory })
    if value == "" then value = default_output end
    local path, err = path_input.resolve(value, directory, context)
    if not path then return nil, err end
    local stat = vim.uv.fs_stat(path)
    if stat and stat.type ~= "directory" then return nil, "The output path is an existing file" end
    return path
end

function M.completion(field, project, manifest_path)
    if field == "manifest" then
        return {
            resolve = function(value) return M.manifest(value, project) end,
            complete = function(value) return path_input.complete(value, project.workspace, project, filenames) end,
        }
    end
    local directory = vim.fs.dirname(manifest_path)
    local context = vim.tbl_extend("force", project, { conanfiledir = directory })
    return {
        resolve = function(value) return M.output(value, project, manifest_path) end,
        complete = function(value) return path_input.complete(value, directory, context) end,
    }
end

function M.save_fields(project, values)
    local settings, err = config.load(project.settings_file)
    if not settings then return false, err end
    for field, value in pairs(values) do
        if value == "" or value == vim.NIL then settings[field] = nil else settings[field] = value end
    end
    return config.save(project.settings_file, settings)
end

function M.save(project, field, value)
    return M.save_fields(project, { [field] = value == nil and vim.NIL or value })
end

M.default_output = default_output
M.filenames = filenames
return M
