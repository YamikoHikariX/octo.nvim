local vim = vim

local M = {}

-- stylua: ignore
local corners = {
  top    = "┌╴",
  middle = "│ ",
  last   = "└╴",
  single = "[ ",
}

---@alias OctoSign {text: string, hl?: string}
---@alias OctoComment { from: number, to: number, dirty: boolean }
---@type table<integer, OctoComment[]>
local comments = {}

---@param buf integer
function M.reset(buf)
  comments[buf] = nil
end

---@param bufnr integer
---@param start_line integer
---@param end_line integer
---@param is_dirty boolean
function M.add(bufnr, start_line, end_line, is_dirty)
  comments[bufnr] = comments[bufnr] or {}
  table.insert(comments[bufnr], { from = start_line, to = end_line, dirty = is_dirty })
end

---Whether a virtual line is below the line it belongs to. Those above are counted first
---@param buf integer
---@param row integer
---@param vnum integer
---@return boolean
local function is_below(buf, row, vnum)
  local above = 0
  local opts = { details = true, type = "virt_lines" }
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, { row, 0 }, { row, -1 }, opts)) do
    local details = mark[4]
    if details and details.virt_lines_above then
      above = above + #details.virt_lines
    end
  end
  return -vnum > above
end

--- Fixes octo's comment rendering to take wrapping into account
---@param buf number
---@param lnum number
---@param vnum number
---@param win number
---@return OctoSign?
function M.get_sign(buf, lnum, vnum, win)
  lnum = lnum - 1
  for _, s in ipairs(comments[buf] or {}) do
    if lnum >= s.from and lnum <= s.to then
      -- Virtual lines around the comment are not part of it
      if vnum < 0 and (lnum == s.from or lnum == s.to) then
        local below = is_below(buf, lnum, vnum)
        if (lnum == s.from and not below) or (lnum == s.to and below) then
          return
        end
      end
      ---@param from integer
      ---@return integer
      local function text_height(from)
        local size = vim.api.nvim_win_text_height(win, { start_row = from, end_row = s.to })
        return size.all - size.fill
      end
      local height = text_height(s.from)
      local height_end = text_height(s.to)
      local corner = corners.middle
      if height == 1 then
        corner = corners.single
      elseif lnum == s.from and vnum == 0 then
        corner = corners.top
      elseif lnum == s.to and vnum == height_end - 1 then
        corner = corners.last
      end
      -- Show last corner when a closed fold encompasses the comment's last line
      if corner == corners.middle then
        local fold_end = vim.fn.foldclosedend(lnum + 1) -- lnum is 0-based, foldclosedend takes 1-based
        if fold_end ~= -1 and (fold_end - 1) >= s.to then
          corner = corners.last
        end
      end
      return { text = corner, hl = s.dirty and "OctoDirty" or "OctoStatusColumn" }
    end
  end
end

---@param sign OctoSign?
---@param len? number
function M.highlight(sign, len)
  sign = sign or { text = "" }
  len = len or 2
  local text = vim.fn.strcharpart(sign.text, 0, len) ---@type string
  text = text .. string.rep(" ", len - vim.fn.strchars(text))
  return sign.hl and ("%#" .. sign.hl .. "#" .. text .. "%*") or text
end

function M.statuscolumn()
  local win = vim.g.statusline_winid
  local buf = vim.api.nvim_win_get_buf(win)
  local components = { "", "" }

  local comment = M.get_sign(buf, vim.v.lnum, vim.v.virtnum, win)

  components[1] = M.highlight(comment)

  if vim.v.virtnum ~= 0 then
    components[2] = "%= "
  end

  return table.concat(components, "")
end

return M
