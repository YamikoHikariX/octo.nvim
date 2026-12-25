---Drafts: write something new in a buffer, `:w` creates it on GitHub.
---
---It looks like the buffer of an issue or PR that exists, with "Pending" for its
---state. The first field is the title, the others take one line each, followed by
---the description. Everything that is not the user's is virtual text:
---
---    Something is broken  Pending
---
---    Repo: owner/repo
---    Labels: bug, ui
---
---    The description starts here
---
---This module only knows about the buffer. What the fields mean, and how to
---create the object, is up to the caller (see `octo.DraftOpts`).

local bubbles = require "octo.ui.bubbles"
local config = require "octo.config"
local constants = require "octo.constants"
local signs = require "octo.ui.signs"
local utils = require "octo.utils"

local M = {}

local namespace = vim.api.nvim_create_namespace "octo_draft"
local field_namespace = vim.api.nvim_create_namespace "octo_draft_fields"

---@class octo.DraftField
---@field name string
---@field label? string how the name is shown, defaults to the name
---@field value? string
---@field values? fun(cb: fun(values: string[])) gets what to complete the field with
---@field list? boolean the field is a comma separated list
---@field known? string[] what `values` gave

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
---@field fields octo.DraftField[] the title, then the details in the order they are shown
---@field body? string
---@field get_before? fun(): string? what else `:w` does now, before it creates the object
---@field notes? octo.DraftNote[]
---@field create fun(values: table<string, string>, body: string, done: octo.DraftDone) creates the object, then calls `done` once

---@class octo.Draft : octo.DraftOpts
---@field bufnr integer
---@field creating boolean
---@field before? string what `get_before` gave last
---@field rows integer[] line of every field, 0-based, -1 for a field without one
---@field marks (integer|false)[] extmark of every field
---@field line_count integer number of lines after the last change
---@field undo integer undo state the rows are from
---@field history table<integer, integer[]> rows by undo state
---@field taggable_users? string[] logins for `@` completion

local drafts = {} ---@type table<integer, octo.Draft>

---@param bufnr? integer defaults to the current buffer
---@return octo.Draft?
function M.get(bufnr)
  return drafts[bufnr or vim.api.nvim_get_current_buf()]
end

---The name of a field as it is shown
---@param field octo.DraftField
---@return string
local function get_label(field)
  return field.label or field.name:sub(1, 1):upper() .. field.name:sub(2)
end

---Draw what is not text: the state, the names of the fields and the hints
---@param draft octo.Draft
---@param rows integer[] line of every field, 0-based, -1 for a field without one
local function place_fields(draft, rows)
  local bufnr = draft.bufnr
  vim.api.nvim_buf_clear_namespace(bufnr, field_namespace, 0, -1)

  ---@param row integer
  ---@param opts vim.api.keyset.set_extmark
  ---@return integer
  local function mark(row, opts)
    return vim.api.nvim_buf_set_extmark(bufnr, field_namespace, row, 0, opts)
  end

  ---@param from integer
  ---@param to integer
  ---@return boolean
  local function is_blank(from, to)
    return vim.trim(table.concat(vim.api.nvim_buf_get_lines(bufnr, from, to, false))) == ""
  end

  draft.marks = {}
  local last = -1
  for i, row in ipairs(rows) do
    draft.marks[i] = false
    if row ~= -1 then
      last = row
      -- One mark follows the line, and tells when it was deleted. It moves along when
      -- text is typed in front of it, so the name is a mark of its own that does not.
      draft.marks[i] = mark(row, {
        end_row = row + 1,
        end_col = 0,
        strict = false,
        invalidate = true,
        hl_group = i == 1 and "OctoIssueTitle" or "OctoDetailsValue",
      })
      if i > 1 then
        mark(row, {
          virt_text = { { get_label(draft.fields[i]) .. ": ", "OctoDetailsLabel" } },
          virt_text_pos = "inline",
          right_gravity = false,
        })
        if is_blank(row, row + 1) then
          mark(row, { virt_text = { { "None yet", "OctoMissingDetails" } } })
        end
      end
    end
  end

  -- Lines above the first detail belong to the title
  if rows[1] ~= -1 then
    local state = bubbles.make_bubble("Pending", "OctoStatePendingBubble")
    if is_blank(0, rows[1] + 1) then
      table.insert(state, 1, { "No title ", "OctoEmpty" })
    end
    mark(0, { virt_text = state })
  end
  if rows[2] and rows[2] ~= -1 then
    mark(rows[2], {
      virt_lines = {
        { { "" } },
        { { "Repo: ", "OctoDetailsLabel" }, { " " .. draft.repo, "OctoDetailsValue" } },
      },
      virt_lines_above = true,
    })
  end
  if last ~= -1 then
    local virt_lines = {
      { { string.format(":w creates this %s, :bd! discards it", draft.label), "OctoMissingDetails" } },
      { { "" } },
    }
    if draft.before then
      table.insert(virt_lines, 1, { { ":w will first " .. draft.before, "WarningMsg" } })
    end
    mark(last, { virt_lines = virt_lines })
  end

  draft.rows = rows
  draft.line_count = vim.api.nvim_buf_line_count(bufnr)

  local body = last + 1
  if body < draft.line_count and is_blank(body, -1) then
    mark(body, { virt_text = { { constants.NO_BODY_MSG, "OctoEmpty" } } })
  end

  -- Nothing here is on GitHub, so all of it is marked as edited
  signs.unplace(bufnr)
  if not vim.tbl_contains(rows, -1) then
    signs.place_signs(bufnr, 0, rows[1], true)
    if rows[2] then
      signs.place_signs(bufnr, rows[1] + 1, last, true)
    end
    signs.place_signs(bufnr, body, math.max(body, draft.line_count - 1), true)
  end
end

---Where the fields are now
---@param draft octo.Draft
---@return integer[] rows 0-based, -1 for a field whose line is gone
local function find_fields(draft)
  local rows = {} ---@type integer[]
  local previous = -1
  local shrunk = vim.api.nvim_buf_line_count(draft.bufnr) < draft.line_count
  for i, id in ipairs(draft.marks) do
    local mark = id and vim.api.nvim_buf_get_extmark_by_id(draft.bufnr, field_namespace, id, { details = true }) or {}
    local row, details = mark[1], mark[3]
    if not row or (details and details.invalid) then
      -- The line was deleted, or replaced if there are as many lines as before
      row = shrunk and -1 or draft.rows[i]
    end
    -- Joining lines leaves two fields on the same one
    rows[i] = row > previous and row or -1
    previous = math.max(previous, rows[i])
  end
  return rows
end

---@param bufnr integer
---@return integer
local function undo_state(bufnr)
  return vim.fn.undotree(bufnr).seq_cur --[[@as integer]]
end

---Keep a line for every field, and one for the description, whatever was edited
---@param draft octo.Draft
---@param force? boolean also in a state that undo went back to
local function repair(draft, force)
  local bufnr = draft.bufnr
  if not vim.bo[bufnr].modifiable then
    return
  end
  local tree = vim.fn.undotree(bufnr)
  if tree.seq_cur ~= draft.undo and draft.history[tree.seq_cur] then
    place_fields(draft, draft.history[tree.seq_cur])
    draft.undo = tree.seq_cur
    return
  end
  if tree.seq_cur < tree.seq_last and not force then
    -- In between two changes that were made at once, e.g. by a macro. Adding a line
    -- here would be a new change, and undo could not go back any further.
    place_fields(draft, find_fields(draft))
    draft.undo = tree.seq_cur
    return
  end

  ---@param row integer
  local function insert_line(row)
    vim.api.nvim_buf_call(bufnr, function()
      -- Make it part of the change that removed the line, so that one `u` undoes both
      pcall(vim.cmd --[[@as function]], "undojoin")
      vim.api.nvim_buf_set_lines(bufnr, row, row, false, { "" })
    end)
  end

  local rows = find_fields(draft)
  local previous = -1
  for i = 1, #rows do
    if rows[i] == -1 then
      local row = previous + 1
      insert_line(row)
      rows[i] = row
      for later = i + 1, #rows do
        rows[later] = rows[later] == -1 and -1 or rows[later] + 1
      end
    end
    previous = rows[i]
  end
  if vim.api.nvim_buf_line_count(bufnr) == previous + 1 then
    insert_line(previous + 1)
  end

  -- Also renews marks of lines that were replaced
  place_fields(draft, rows)
  draft.undo = undo_state(bufnr)
  draft.history[draft.undo] = rows
end

---The field on a line of a draft
---@param draft octo.Draft
---@param row integer 0-based
---@return octo.DraftField? field nil in the description
function M.field_at(draft, row)
  for i, field_row in ipairs(draft.rows) do
    if row <= field_row then
      -- A field may be written on several lines, up to the next one
      return draft.fields[row == field_row and i or math.max(i - 1, 1)]
    end
  end
end

---@param draft octo.Draft
---@return table<string, string> values
---@return string body
local function read(draft)
  local lines = vim.api.nvim_buf_get_lines(draft.bufnr, 0, -1, false)
  local values = {} ---@type table<string, string>
  for i, field in ipairs(draft.fields) do
    local first = i == 1 and 1 or draft.rows[i] + 1
    local last = draft.rows[i + 1] or draft.rows[i] + 1
    local parts = vim.tbl_filter(function(line) ---@param line string
      return line ~= ""
    end, vim.tbl_map(vim.trim, vim.list_slice(lines, first, last)))
    values[field.name] = table.concat(parts, field.list and ", " or " ")
  end

  local body = table.concat(lines, "\n", draft.rows[#draft.rows] + 2)
  -- Blank lines around the body go, the indent of its first line stays
  body = body:gsub("^%s*\n", ""):gsub("%s+$", "")
  return values, body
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
  local lines, rows = {}, {} ---@type string[], integer[]
  for i, field in ipairs(draft.fields) do
    -- Values take one line each
    lines[i] = (field.value or ""):gsub("%s*\n%s*", " ")
    rows[i] = i - 1
  end
  vim.list_extend(lines, vim.split((draft.body or ""):gsub("\r\n", "\n"), "\n"))

  vim.api.nvim_buf_clear_namespace(bufnr, namespace, 0, -1)
  -- Undo must not go back to before the initial content
  local undolevels = vim.bo[bufnr].undolevels
  vim.bo[bufnr].undolevels = -1
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].undolevels = undolevels

  place_fields(draft, rows)
  render_notes(draft, #rows)
  draft.undo = undo_state(bufnr)
  draft.history = { [draft.undo] = rows }
  vim.bo[bufnr].modified = false
end

---Find out again what `:w` does before it creates the object, and show it
---@param bufnr integer
function M.refresh(bufnr)
  local draft = drafts[bufnr]
  if not draft or not draft.get_before or draft.creating then
    return
  end
  local before = draft.get_before()
  if before ~= draft.before then
    draft.before = before
    place_fields(draft, draft.rows)
  end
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
  draft.before = draft.get_before and draft.get_before()
  render(draft)
  fetch_mentions(draft)

  for _, field in ipairs(draft.fields) do
    if field.values then
      field.values(function(values)
        field.known = values
      end)
    end
  end

  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "TextChangedP" }, {
    buffer = bufnr,
    callback = function()
      repair(draft)
    end,
  })
  -- E.g. after a commit in another window or program
  vim.api.nvim_create_autocmd({ "BufEnter", "FocusGained" }, {
    buffer = bufnr,
    callback = function()
      M.refresh(bufnr)
    end,
  })
  vim.api.nvim_create_autocmd({ "BufUnload", "BufWipeout" }, {
    buffer = bufnr,
    callback = function()
      -- `:edit!` unloads the buffer as well, but it is back by then
      vim.schedule(function()
        if vim.api.nvim_buf_is_loaded(bufnr) then
          return
        end
        -- The text is gone, so leave nothing to go back to
        drafts[bufnr] = nil
        signs.unplace(bufnr)
        if vim.api.nvim_buf_is_valid(bufnr) then
          vim.api.nvim_buf_delete(bufnr, { force = true })
        end
      end)
    end,
  })

  vim.api.nvim_set_current_buf(bufnr)
  vim.bo[bufnr].buftype = "acwrite"
  vim.bo[bufnr].filetype = "octo"
  vim.bo[bufnr].omnifunc = "v:lua.octo_omnifunc"
  require("octo.model.octo-buffer").set_window_options()
  vim.api.nvim_win_set_cursor(0, { 1, #vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1] })
  return bufnr
end

---Complete the value of a field, for |complete-functions|
---@param draft octo.Draft
---@param findstart integer
---@param base string
---@return integer|{ word: string }[]? result nil where there is no such field
function M.complete(draft, findstart, base)
  local cursor = vim.api.nvim_win_get_cursor(0)
  local field = M.field_at(draft, cursor[1] - 1)
  if not field or not field.values then
    return
  end
  local line = vim.api.nvim_get_current_line()
  if findstart == 1 then
    local before = line:sub(1, cursor[2])
    local value = field.list and before:match "[^,]*$" or before
    return #before - #value:gsub("^%s+", "")
  end

  local used = {} ---@type table<string, boolean>
  for value in vim.gsplit(field.list and line or "", ",") do
    used[vim.trim(value):lower()] = true
  end
  local matches = {} ---@type { word: string }[]
  for _, value in ipairs(field.known or {}) do
    local lower = value:lower()
    if lower:find(base:lower(), 1, true) and (not used[lower] or lower == base:lower()) then
      matches[#matches + 1] = { word = value }
    end
  end
  return matches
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

  M.refresh(bufnr)
  -- Until it exists on GitHub, `:q` and `:wq` must not drop the text
  vim.bo[bufnr].modified = true

  repair(draft, true)
  local values, body = read(draft)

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
