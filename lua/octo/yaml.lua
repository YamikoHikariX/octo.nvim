---Reads the YAML that GitHub's issue forms are written in: block and flow
---collections, plain, quoted and block scalars, comments. Anchors, aliases and
---tags are errors.
---
---Scalars are returned as the text in the file, so `3.10` stays "3.10" and
---`true` is "true". A missing value is "".

local M = {}

---@alias octo.YamlValue string|table

---@class octo.YamlReader
---@field lines string[]
---@field row integer line to read next
local Reader = {}
Reader.__index = Reader

local ESCAPES = {
  ["0"] = "\0",
  a = "\a",
  b = "\b",
  t = "\t",
  n = "\n",
  v = "\v",
  f = "\f",
  r = "\r",
  e = "\27",
}
local HEX_ESCAPES = { x = 2, u = 4, U = 8 } ---@type table<string, integer>

---@param line string
---@return integer
local function indent_of(line)
  return #line:match "^ *"
end

---@param text string
---@return boolean
local function is_blank_or_comment(text)
  return text:match "^%s*$" ~= nil or text:match "^%s*#" ~= nil
end

---@param text string line without its indent
---@return boolean
local function is_list_item(text)
  return text == "-" or text:match "^%-%s" ~= nil
end

---@param msg string
function Reader:fail(msg)
  error(string.format("line %d: %s", math.min(self.row, #self.lines), msg), 0)
end

---Move to the next line with content
---@return string? line nil at the end of the document
function Reader:peek()
  while self.lines[self.row] and is_blank_or_comment(self.lines[self.row]) do
    self.row = self.row + 1
  end
  return self.lines[self.row]
end

---Join a line of a plain or quoted scalar with the lines it continues on
---@param text string
---@param blanks integer number of blank lines in between
---@param line string
---@return string
local function fold(text, blanks, line)
  return text:gsub("%s+$", "") .. (blanks == 0 and " " or ("\n"):rep(blanks)) .. vim.trim(line)
end

---Take the next line of a multi-line scalar
---@return string? line
---@return integer blanks number of blank lines before it
function Reader:continuation()
  local blanks = 0
  while self.lines[self.row] and self.lines[self.row]:match "^%s*$" do
    blanks = blanks + 1
    self.row = self.row + 1
  end
  local line = self.lines[self.row]
  self.row = self.row + 1
  return line, blanks
end

---@param text string
---@param quote string
---@return integer? position of the closing quote of a string starting at 1
local function closing_quote(text, quote)
  local pos = 2
  while pos <= #text do
    local char = text:sub(pos, pos)
    if quote == '"' and char == "\\" then
      pos = pos + 1
    elseif char == quote then
      if quote == "'" and text:sub(pos + 1, pos + 1) == "'" then
        pos = pos + 1
      else
        return pos
      end
    end
    pos = pos + 1
  end
end

---@param text string what is between the quotes
---@param quote string
---@return string
function Reader:unescape(text, quote)
  if quote == "'" then
    return (text:gsub("''", "'"))
  end
  local out = {} ---@type string[]
  local pos = 1 ---@type integer
  while pos <= #text do
    local char = text:sub(pos, pos)
    if char == "\\" then
      local name = text:sub(pos + 1, pos + 1)
      pos = pos + 1
      local digits = HEX_ESCAPES[name] ---@type integer?
      if digits then
        local code = tonumber(text:sub(pos + 1, pos + digits), 16)
        if not code then
          self:fail("bad escape \\" .. name)
        end
        char = vim.fn.nr2char(code --[[@as integer]], true)
        pos = pos + digits --[[@as integer]]
      else
        char = ESCAPES[name] or name
      end
    end
    out[#out + 1] = char
    pos = pos + 1
  end
  return table.concat(out)
end

---Read a quoted string, which may go on over the next lines
---@param text string starts with the quote
---@return string value
---@return string rest what follows the closing quote
function Reader:quoted(text)
  local quote = text:sub(1, 1)
  local close = closing_quote(text, quote)
  while not close do
    local line, blanks = self:continuation()
    if not line then
      self:fail "a quoted string is not closed"
    end
    ---@cast line string
    local backslashes = #text:match "\\*$"
    if quote == '"' and blanks == 0 and backslashes % 2 == 1 then
      text = text:sub(1, -2) .. vim.trim(line)
    else
      text = fold(text, blanks, line)
    end
    close = closing_quote(text, quote)
  end
  return self:unescape(text:sub(2, close - 1), quote), text:sub(close + 1)
end

---Read a flow collection (`[a, b]`, `{ a: b }`), which may go on over the next lines
---@param text string starts with the bracket
---@return octo.YamlValue
function Reader:flow(text)
  local pos = 1

  ---@return string char at the first position that is not blank or a comment
  local function skip()
    while true do
      local char = text:sub(pos, pos)
      if char == "" then
        local line = self.lines[self.row]
        if not line then
          self:fail "a list is not closed"
        end
        self.row = self.row + 1
        text = text .. "\n" .. line
      elseif char:match "%s" then
        pos = pos + 1
      elseif char == "#" and text:sub(pos - 1, pos - 1):match "%s" then
        pos = text:find("\n", pos, true) or #text + 1
      else
        return char
      end
    end
  end

  local value ---@type fun(): octo.YamlValue

  ---@param stop string characters that end a plain scalar
  ---@return string
  local function scalar(stop)
    local char = skip()
    if char == '"' or char == "'" then
      local str, rest = self:quoted(text:sub(pos))
      text, pos = rest, 1
      return str
    end
    local from = pos
    while true do
      local at = text:sub(pos, pos)
      if at == "" or at:match(stop) or (at == ":" and text:sub(pos + 1):match "^[%s,%]}]") then
        break
      end
      if at == "#" and text:sub(pos - 1, pos - 1):match "%s" then
        break
      end
      pos = pos + 1
    end
    return (vim.trim(text:sub(from, pos - 1)):gsub("%s*\n%s*", " "))
  end

  ---@return octo.YamlValue
  function value()
    local open = skip()
    if open ~= "[" and open ~= "{" then
      return scalar "[,%]}\n]"
    end
    local close = open == "[" and "]" or "}"
    local result = {} ---@type table<string|integer, octo.YamlValue>
    pos = pos + 1
    while skip() ~= close do
      if open == "[" then
        result[#result + 1] = value()
      else
        local key = scalar "[,}\n]"
        if skip() == ":" then
          pos = pos + 1
          result[key] = value()
        else
          result[key] = ""
        end
      end
      local char = skip()
      if char == "," then
        pos = pos + 1
      elseif char ~= close then
        self:fail("expected , or " .. close)
      end
    end
    pos = pos + 1
    return result
  end

  local result = value()
  if not is_blank_or_comment(text:sub(pos)) then
    self:fail "unexpected text after a list"
  end
  return result
end

---Read a block scalar (`|` or `>`)
---@param header string
---@param parent integer indent of the collection the scalar is in
---@return string
function Reader:block(header, parent)
  local style, options = header:match "^([|>])([%d+-]*)"
  if not is_blank_or_comment(header:sub(#style + #options + 1)) then
    self:fail "unexpected text after | or >"
  end
  local digit = options:match "%d" ---@type string?
  local indent = digit and math.max(parent, 0) + tonumber(digit) or nil

  local lines = {} ---@type string[]
  while self.lines[self.row] do
    local line = self.lines[self.row]
    if line:match "^%s*$" then
      lines[#lines + 1] = indent and line:sub(indent + 1) or ""
    else
      indent = indent or indent_of(line)
      if indent <= parent or indent_of(line) < indent then
        break
      end
      lines[#lines + 1] = line:sub(indent + 1)
    end
    self.row = self.row + 1
  end

  local last = #lines
  while last > 0 and lines[last] == "" do
    last = last - 1
  end
  local trailing = #lines - last

  local text = ""
  if style == "|" then
    text = table.concat(lines, "\n", 1, last)
  else
    local previous ---@type string?
    local blanks = 0
    for i = 1, last do
      local line = lines[i]
      if line == "" then
        blanks = blanks + 1
      else
        if not previous then
          text = ("\n"):rep(blanks) .. line
        elseif previous:match "^%s" or line:match "^%s" then
          text = text .. ("\n"):rep(blanks + 1) .. line
        else
          text = text .. (blanks == 0 and " " or ("\n"):rep(blanks)) .. line
        end
        previous, blanks = line, 0
      end
    end
  end

  if options:find("-", 1, true) then
    return text
  elseif options:find("+", 1, true) then
    return text .. ("\n"):rep(trailing + (last > 0 and 1 or 0))
  end
  return last > 0 and text .. "\n" or ""
end

---@param text string
---@return string
local function strip_comment(text)
  return (text:gsub("%s+#.*$", ""):gsub("%s+$", ""))
end

---Read a value that starts in the middle of a line
---@param text string not blank
---@param parent integer indent of the collection the value is in
---@return octo.YamlValue
function Reader:inline(text, parent)
  local first = text:sub(1, 1)
  if first == "|" or first == ">" then
    return self:block(text, parent)
  elseif first == "[" or first == "{" then
    return self:flow(text)
  elseif first == '"' or first == "'" then
    local value, rest = self:quoted(text)
    if not is_blank_or_comment(rest) then
      self:fail "unexpected text after a quoted string"
    end
    return value
  elseif first:match "[&*!%%@`]" then
    self:fail("cannot read a value starting with " .. first)
  end

  local value = strip_comment(text)
  if value ~= text:gsub("%s+$", "") then
    return value -- a comment ends the scalar
  end
  while true do
    local row = self.row
    local line, blanks = self:continuation()
    if not line or indent_of(line) <= parent or is_blank_or_comment(line) then
      self.row = row
      return value
    end
    value = fold(value, blanks, strip_comment(line))
  end
end

---Split a `key: value` line
---@param text string
---@return string? key nil if it is not one
---@return string? rest
function Reader:key(text)
  local first = text:sub(1, 1)
  if first == '"' or first == "'" then
    local close = closing_quote(text, first)
    local rest = close and text:sub(close + 1):match "^%s*:(.*)$"
    if rest and (rest == "" or rest:match "^%s") then
      return self:unescape(text:sub(2, close - 1), first), vim.trim(rest)
    end
    return
  elseif first:match "[%[{|>]" then
    return
  end
  local from = 1
  while true do
    local pos = text:find(":", from, true)
    if not pos or text:sub(1, pos):find "%s#" then
      return
    end
    local rest = text:sub(pos + 1)
    if rest == "" or rest:match "^%s" then
      return vim.trim(text:sub(1, pos - 1)), vim.trim(rest)
    end
    from = pos + 1
  end
end

---Read the value that starts on the next line with content
---@param parent integer indent of the collection the value is in
---@return octo.YamlValue
function Reader:node(parent)
  local line = self:peek()
  if not line or indent_of(line) <= parent then
    return ""
  end
  local indent = indent_of(line)
  local text = line:sub(indent + 1)
  if is_list_item(text) then
    return self:sequence(indent)
  elseif self:key(text) then
    return self:mapping(indent)
  end
  self.row = self.row + 1
  return self:inline(text, parent)
end

---@param indent integer
---@return octo.YamlValue[]
function Reader:sequence(indent)
  local result = {} ---@type octo.YamlValue[]
  while true do
    local line = self:peek()
    if not line or indent_of(line) ~= indent or not is_list_item(line:sub(indent + 1)) then
      break
    end
    -- What follows the dash is a value of its own, indented by the dash
    self.lines[self.row] = (" "):rep(indent + 1) .. line:sub(indent + 2)
    result[#result + 1] = self:node(indent)
  end
  return result
end

---@param indent integer
---@return table<string, octo.YamlValue>
function Reader:mapping(indent)
  local result = {} ---@type table<string, octo.YamlValue>
  while true do
    local line = self:peek()
    if not line or indent_of(line) ~= indent then
      break
    end
    local key, rest = self:key(line:sub(indent + 1))
    if not key then
      self:fail "expected `key: value`"
    end
    ---@cast key string
    ---@cast rest string
    if result[key] ~= nil then
      self:fail("repeated key " .. key)
    end
    self.row = self.row + 1
    if not is_blank_or_comment(rest) then
      result[key] = self:inline(rest, indent)
    else
      local next_line = self:peek()
      -- A list may be on the same level as the key it belongs to
      if next_line and indent_of(next_line) == indent and is_list_item(next_line:sub(indent + 1)) then
        result[key] = self:sequence(indent)
      else
        result[key] = self:node(indent)
      end
    end
  end
  return result
end

---@param text string
---@return octo.YamlValue? value nil if it cannot be read
---@return string? err
function M.parse(text)
  local lines = vim.split(text:gsub("^\239\187\191", ""):gsub("\r\n", "\n"), "\n")
  for i, line in ipairs(lines) do
    if line:match "^%.%.%.%s*$" then -- end of the document
      lines = vim.list_slice(lines, 1, i - 1)
      break
    end
  end
  local reader = setmetatable({ lines = lines, row = 1 }, Reader)
  local ok, result = pcall(function()
    local first = reader:peek()
    if first and first:match "^%-%-%-%s*$" then
      reader.row = reader.row + 1
    end
    local value = reader:node(-1)
    if reader:peek() then
      reader:fail "unexpected indent"
    end
    return value
  end)
  if not ok then
    return nil, tostring(result)
  end
  return result
end

return M
