local M = {}
local prefix = "OrchDependency"

function M.group(role)
    return prefix .. role
end

local function color(group, key)
    local ok, value = pcall(vim.api.nvim_get_hl, 0, { name = group, link = false })
    return ok and value[key] or nil
end

local function mix(base, other, amount)
    if not base then return nil end
    local value = 0
    for _, channel in ipairs({ 16, 8, 0 }) do
        local scale = 2 ^ channel
        local from = math.floor(base / scale) % 256
        local to = math.floor(other / scale) % 256
        value = value + math.floor(from + (to - from) * amount + 0.5) * scale
    end
    return value
end

function M.apply()
    local background = color("Normal", "bg")
    local foreground = color("Normal", "fg") or 0xd7dce4
    local muted = color("Comment", "fg") or mix(foreground, background or 0x202530, 0.32)
    local accent = color("DiagnosticInfo", "fg") or color("Title", "fg") or 0x79b8ff
    local green = color("DiagnosticOk", "fg") or color("String", "fg") or 0x94d47b
    local amber = color("DiagnosticWarn", "fg") or 0xe7be73
    local purple = color("Special", "fg") or 0xc3a0ef
    local red = color("DiagnosticError", "fg") or 0xf07178
    local groups = {
        Frame = { fg = foreground, bg = background },
        Rail = { fg = foreground, bg = mix(background, accent, 0.085) },
        Surface = { fg = foreground, bg = mix(background, foreground, 0.022) },
        Details = { fg = foreground, bg = mix(background, accent, 0.045) },
        Search = { fg = foreground, bg = mix(background, accent, 0.12) },
        Bar = { fg = foreground, bg = mix(background, foreground, 0.085) },
        Title = { fg = accent, bold = true },
        Head = { fg = muted, bold = true },
        Focus = { fg = accent, bold = true, underline = true },
        Active = { fg = accent, bold = true, bg = mix(background, accent, 0.19) },
        Selection = { bg = mix(background, accent, 0.23), reverse = background == nil },
        Separator = { fg = mix(background, foreground, 0.24) or muted },
        Text = { fg = foreground },
        Muted = { fg = muted },
        Version = { fg = purple },
        Key = { fg = accent, bold = true },
        Installed = { fg = green },
        Available = { fg = accent },
        Outdated = { fg = amber, bold = true },
        Pending = { fg = purple, bold = true },
        Broken = { fg = red, bold = true },
        Progress = { fg = accent, bold = true },
        Added = { fg = green },
        Removed = { fg = red },
    }
    for role, definition in pairs(groups) do
        vim.api.nvim_set_hl(0, M.group(role), definition)
    end
end

return M
