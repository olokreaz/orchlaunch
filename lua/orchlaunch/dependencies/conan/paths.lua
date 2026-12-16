local config = require("orchlaunch.config")
local path_input = require("orchlaunch.dependencies.path")
local M = {}

local filename = "conanfile.txt"
local default_output = "${conanfiledir}/build/conan"

local function nearest(name, start, stop)
    return vim.fs.find(name, { path = start, stop = stop, upward = true, type = "file" })[1]
end

local function is_directory(path)
    local stat = vim.uv.fs_stat(path)
    return stat and stat.type == "directory"
end

function M.project()
    local state = require("orchlaunch.state")
    local cwd = vim.fn.getcwd()
    local root, orch = require("orchlaunch.project").locate(cwd)
    local standalone = not root and nearest(".orch-conan.json", cwd)
    local loaded = root and state.is_loaded() and state.root() == root
    local configured = loaded and state.cmake_source_dir_raw()
    local cmake = nearest("CMakeLists.txt", cwd)
    local conan = nearest(filename, cwd, root and vim.fs.dirname(root) or nil)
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
        default_manifest = vim.fs.joinpath(directory, filename),
    }
end

function M.manifest(value, project)
    if value == "" then return project.default_manifest end
    local path, err = path_input.resolve(value, project.workspace, project)
    if not path then return nil, err end
    if is_directory(path) then path = vim.fs.joinpath(path, filename) end
    if vim.fs.basename(path) ~= filename then return nil, "Choose conanfile.txt or its directory" end
    if not is_directory(vim.fs.dirname(path)) then return nil, "The manifest directory does not exist" end
    local stat = vim.uv.fs_stat(path)
    if stat and stat.type ~= "file" then return nil, "Choose a regular conanfile.txt file" end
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
            complete = function(value) return path_input.complete(value, project.workspace, project, filename) end,
        }
    end
    local directory = vim.fs.dirname(manifest_path)
    local context = vim.tbl_extend("force", project, { conanfiledir = directory })
    return {
        resolve = function(value) return M.output(value, project, manifest_path) end,
        complete = function(value) return path_input.complete(value, directory, context) end,
    }
end

function M.save(project, field, value)
    local settings, err = config.load(project.settings_file)
    if not settings then return false, err end
    settings[field] = value ~= "" and value or nil
    return config.save(project.settings_file, settings)
end

M.default_output = default_output
return M
