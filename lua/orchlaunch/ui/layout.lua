-- Rectangle helpers shared by responsive workspaces. Tracks may have a fixed
-- size or a relative weight; the last flexible track receives the remainder.
local M = {}

function M.viewport()
    local tabline = (vim.o.showtabline == 2 or (vim.o.showtabline == 1 and #vim.api.nvim_list_tabpages() > 1)) and 1
        or 0
    local statusline = vim.o.laststatus == 0 and 0 or 1
    return {
        row = tabline,
        col = 0,
        width = math.max(1, vim.o.columns),
        height = math.max(1, vim.o.lines - tabline - math.max(1, vim.o.cmdheight) - statusline),
    }
end

--- Split a rectangle along one axis. A number is a fixed size; a table with
--- `weight` specifies a flexible track. Outputs use the same order as tracks.
function M.split(box, axis, tracks)
    if not box then
        return {}
    end
    assert(axis == "horizontal" or axis == "vertical", "Invalid layout axis")
    local dimension, origin = axis == "horizontal" and "width" or "height", axis == "horizontal" and "col" or "row"
    local fixed, weight = 0, 0
    for _, track in ipairs(tracks) do
        if type(track) == "number" then
            fixed = fixed + math.max(0, track)
        else
            weight = weight + math.max(0, track.weight or 1)
        end
    end
    local remaining = math.max(0, box[dimension] - fixed)
    local offset, results = 0, {}
    for index, track in ipairs(tracks) do
        local size
        if type(track) == "number" then
            size = math.max(0, math.floor(track))
        else
            local ratio = math.max(0, track.weight or 1)
            size = weight > 0 and math.floor(remaining * ratio / weight) or 0
            remaining, weight = remaining - size, weight - ratio
        end
        size = math.min(size, math.max(0, box[dimension] - offset))
        if size > 0 then
            local rectangle = vim.tbl_extend("force", {}, box)
            rectangle[dimension] = size
            rectangle[origin] = box[origin] + offset
            results[index] = rectangle
        end
        offset = offset + size
    end
    return results
end

return M
