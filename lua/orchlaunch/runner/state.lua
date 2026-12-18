-- OrchLaunch — the one cancellable step that may be running (a CMake step, a
-- native launch, or the CMake load). Shared by every runner part so that
-- `cancel` and the finish handlers always see the same job.

local M = {}

local active_job = nil
local active_label = nil
local jobs = {}
local sequence = 0
local terminals = {}
local cancelled = setmetatable({}, { __mode = "k" })

function M.cancel_job(job)
    cancelled[job] = true
end

function M.was_cancelled(job)
    if job and cancelled[job] then
        cancelled[job] = nil
        return true
    end
    return false
end

function M.track_terminal(channel)
    terminals[channel] = true
end

function M.running_terminal()
    for channel in pairs(terminals) do
        if vim.fn.jobwait({ channel }, 0)[1] == -1 then
            return true
        end
        terminals[channel] = nil
    end
    return false
end

--- Returns the running job and its label, if any.
---@return vim.SystemObj? job
---@return string? label
function M.get()
    return active_job, active_label
end

--- Records `job` as the running step.
---@param job vim.SystemObj
---@param label string
function M.set(job, label)
    if not job then
        return
    end
    sequence = sequence + 1
    jobs[job] = { label = label, sequence = sequence }
    active_job = job
    active_label = label
end

--- Forgets the running step (without killing it).
function M.clear()
    active_job = nil
    active_label = nil
    jobs = {}
end

--- Clears the running step only if it is still `job`. A finished older job
--- must not erase a newer one that has taken over.
---@param job vim.SystemObj
function M.clear_if(job)
    if not job then
        return
    end
    jobs[job] = nil
    if active_job == job then
        active_job, active_label = nil, nil
        local newest = -1
        for candidate, item in pairs(jobs) do
            if item.sequence > newest then
                newest = item.sequence
                active_job, active_label = candidate, item.label
            end
        end
    end
end

return M
