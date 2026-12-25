---Drafts: write something new in a buffer, `:w` creates it on GitHub.
---
---The buffer starts with a header holding one `name: value` line per field,
---followed by the body:
---
---    ---
---    title: Something is broken
---    labels: bug, ui
---    ---
---
---    The body
---
---This module only knows about the buffer. What the fields mean, and how to
---create the object, is up to the caller (see `octo.DraftOpts`).

local config = require "octo.config"
local utils = require "octo.utils"

local M = {}

local HEADER_MARK = "---"
local namespace = vim.api.nvim_create_namespace "octo_draft"

---@class octo.DraftField
---@field name string
---@field value? string

---Hint about a line of the body. It is shown next to the text, never part of it
---@class octo.DraftNote
---@field line integer line of the body
---@field above? string[]
---@field side? string
---@field below? string[]

---@class octo.DraftCreated
---@field message string shown once the object exists
---@field open fun() shows the created object in the current window

---@alias octo.DraftDone fun(err: string?, created: octo.DraftCreated?)

---@class octo.DraftOpts
---@field repo string full repository name (e.g. "owner/repo")
---@field kind string kind of object, as used in octo:// buffer names (e.g. "issue")
---@field label string how the object is called in messages (e.g. "issue")
---@field fields octo.DraftField[] header fields, in the order they are shown
---@field body? string
---@field notes? octo.DraftNote[]
---@field create fun(values: table<string, string>, body: string, done: octo.DraftDone) creates the object, then calls `done` once

---@class octo.Draft : octo.DraftOpts
---@field bufnr integer
---@field creating boolean
---@field taggable_users? string[] logins for `@` completion

local drafts = {} ---@type table<integer, octo.Draft>

---@param bufnr? integer defaults to the current buffer
---@return octo.Draft?
function M.get(bufnr)
  return drafts[bufnr or vim.api.nvim_get_current_buf()]
end

---Split the lines of a draft into its header values and body
---@param lines string[]
---@param fields octo.DraftField[]
---@return table<string, string>? values nil if the header is broken
---@return string body_or_error
function M.parse(lines, fields)
  local known = {} ---@type table<string, boolean>
  for _, field in ipairs(fields) do
    known[field.name] = true
  end

  if vim.trim(lines[1] or "") ~= HEADER_MARK then
    return nil, "The first line must be " .. HEADER_MARK
  end

  local values = {} ---@type table<string, string>
  for i = 2, #lines do
    local line = lines[i]
    if vim.trim(line) == HEADER_MARK then
      local body = table.concat(lines, "\n", i + 1)
      -- Blank lines around the body go, the indent of its first line stays
      body = body:gsub("^%s*\n", ""):gsub("%s+$", "")
      return values, body
    end
    if vim.trim(line) ~= "" then
      local name, value = line:match "^%s*([%w_-]+)%s*:(.*)$"
      if not name then
        return nil, string.format("Line %d is not a `name: value` line", i)
      end
      if not known[name] then
        return nil, string.format("Unknown field on line %d: %s", i, name)
      end
      values[name] = vim.trim(value)
    end
  end
  return nil, "The header is not closed with " .. HEADER_MARK
end

---Virtual lines do not wrap by themselves
---@param lines string[]
---@return [string, string][][] virt_lines
local function wrap_note(lines)
  local width = math.max(math.min(vim.api.nvim_win_get_width(0) - 4, 90), 20)
  local wrapped = {} ---@type [string, string][][]
  for _, line in ipairs(lines) do
    local indent = line:match "^%s*" --[[@as string]]
    local current = indent ---@type string
    for word in line:gmatch "%S+" do
      ---@type string
      local longer = vim.trim(current) == "" and current .. word or current .. " " .. word
      if vim.trim(current) ~= "" and vim.fn.strdisplaywidth(longer) > width then
        wrapped[#wrapped + 1] = { { current, "Comment" } }
        longer = indent .. word
      end
      current = longer
    end
    wrapped[#wrapped + 1] = { { current, "Comment" } }
  end
  return wrapped
end

---@param draft octo.Draft
---@param offset integer number of lines above the body
local function render_notes(draft, offset)
  for _, note in ipairs(draft.notes or {}) do
    local row = offset + note.line - 1
    if note.above and #note.above > 0 then
      vim.api.nvim_buf_set_extmark(draft.bufnr, namespace, row, 0, {
        virt_lines = wrap_note(note.above),
        virt_lines_above = true,
      })
    end
    if note.side or (note.below and #note.below > 0) then
      vim.api.nvim_buf_set_extmark(draft.bufnr, namespace, row, 0, {
        virt_text = note.side and { { note.side, "Comment" } } or nil,
        virt_lines = note.below and #note.below > 0 and wrap_note(note.below) or nil,
      })
    end
  end
end

---Fill the buffer with the initial content, dropping any edits
---@param draft octo.Draft
local function render(draft)
  local bufnr = draft.bufnr
  local lines = { HEADER_MARK }
  for _, field in ipairs(draft.fields) do
    -- Values take one line each
    local value = (field.value or ""):gsub("%s*\n%s*", " ")
    lines[#lines + 1] = field.name .. ": " .. value
  end
  vim.list_extend(lines, { HEADER_MARK, "" })
  local offset = #lines
  vim.list_extend(lines, vim.split((draft.body or ""):gsub("\r\n", "\n"), "\n"))

  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.api.nvim_buf_clear_namespace(bufnr, namespace, 0, -1)
  vim.api.nvim_buf_set_extmark(bufnr, namespace, 0, 0, {
    virt_text = {
      { string.format("  New %s in %s  (:w creates it, :q! discards it)", draft.label, draft.repo), "Comment" },
    },
  })
  render_notes(draft, offset)
  vim.bo[bufnr].modified = false
end

---Restore the initial content of a draft (`:edit!`)
---@param bufnr integer
function M.reset(bufnr)
  local draft = drafts[bufnr]
  if draft and not draft.creating then
    render(draft)
  end
end

---@param draft octo.Draft
---@return string
local function buffer_name(draft)
  local base = string.format("octo://%s/%s/new", draft.repo, draft.kind)
  local name, count = base, 1
  while vim.fn.bufexists(name) == 1 do
    count = count + 1
    name = base .. "-" .. count
  end
  return name
end

---Load what `@` and `#` complete to
---@param draft octo.Draft
local function fetch_mentions(draft)
  local OctoBuffer = require("octo.model.octo-buffer").OctoBuffer
  -- These only read the fields set here, so a draft can stand in for a buffer
  local buffer = draft --[[@as any]]
  buffer.node = { participants = { nodes = {} } }
  buffer.commentsMetadata = {}
  OctoBuffer.async_fetch_taggable_users(buffer)
  OctoBuffer.async_fetch_issues(buffer)
end

---Open a draft in the current window
---@param opts octo.DraftOpts
---@return integer bufnr
function M.open(opts)
  local bufnr = vim.api.nvim_create_buf(true, false)
  local draft = vim.tbl_extend("force", {}, opts, { bufnr = bufnr, creating = false }) --[[@as octo.Draft]]
  drafts[bufnr] = draft

  vim.bo[bufnr].swapfile = false
  vim.api.nvim_buf_set_name(bufnr, buffer_name(draft))
  render(draft)
  fetch_mentions(draft)

  vim.api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
    buffer = bufnr,
    callback = function()
      drafts[bufnr] = nil
    end,
  })

  vim.api.nvim_set_current_buf(bufnr)
  vim.bo[bufnr].buftype = "acwrite"
  vim.bo[bufnr].filetype = "octo"
  vim.bo[bufnr].omnifunc = "v:lua.octo_omnifunc"
  vim.api.nvim_win_set_cursor(0, { 2, #vim.api.nvim_buf_get_lines(bufnr, 1, 2, false)[1] })
  return bufnr
end

---Close the draft and show what it became in its window, if it still has one
---@param draft octo.Draft
---@param created octo.DraftCreated
local function finish(draft, created)
  utils.info(created.message)
  if not vim.api.nvim_buf_is_valid(draft.bufnr) then
    return
  end
  local win = vim.fn.win_findbuf(draft.bufnr)[1]
  if win then
    vim.api.nvim_set_current_win(win)
    created.open()
  end
  vim.api.nvim_buf_delete(draft.bufnr, { force = true })
end

---Create the object described by a draft (`:write`). Waits for GitHub, so that
---`:wq` only closes the window once the object exists.
---@param bufnr integer
function M.submit(bufnr)
  local draft = drafts[bufnr]
  if not draft then
    return
  end
  if draft.creating then
    utils.info(string.format("Already creating this %s", draft.label))
    return
  end

  -- Until it exists on GitHub, `:q` and `:wq` must not drop the text
  vim.bo[bufnr].modified = true

  local values, body = M.parse(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), draft.fields)
  if not values then
    utils.error(body)
    return
  end

  draft.creating = true
  vim.bo[bufnr].modifiable = false
  local writing = true
  local result ---@type octo.DraftCreated?

  -- The buffer can only be replaced after `:write` is done with it
  local function finish_later()
    if result and not writing then
      vim.schedule(function()
        finish(draft, result)
      end)
    end
  end

  ---@param err string?
  ---@param created octo.DraftCreated?
  local function done(err, created)
    if not draft.creating then
      return
    end
    draft.creating = false
    if vim.api.nvim_buf_is_valid(bufnr) then
      vim.bo[bufnr].modifiable = true
      vim.bo[bufnr].modified = created == nil
    end
    if created then
      result = created
      finish_later()
    else
      utils.error(string.format("Could not create the %s: %s", draft.label, err or "no answer from GitHub"))
    end
  end

  local ok, err = pcall(draft.create, values, body, done)
  if not ok then
    done(tostring(err))
    return
  end

  vim.wait(config.values.timeout, function()
    return not draft.creating
  end, 20)
  writing = false
  finish_later()
  if draft.creating then
    utils.info(string.format("Still waiting for GitHub to create the %s", draft.label))
  end
end

return M
