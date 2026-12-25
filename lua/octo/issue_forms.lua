---Issue forms (`.github/ISSUE_TEMPLATE/*.yml`) as issue templates.
---
---GitHub's API does not list forms, so they are read from the repository. A form
---becomes Markdown the way GitHub posts one that was filled in on the web: a
---`### label` heading per field, followed by the answer.

local yaml = require "octo.yaml"

local M = {}

local NO_RESPONSE = "_No response_"

---@class octo.IssueFormField
---@field label string
---@field required boolean
---@field checks string[] labels of the checkboxes that have to be checked

---@class octo.IssueForm
---@field fields octo.IssueFormField[]
---@field notes octo.DraftNote[] what the form tells about its fields
---@field enforced boolean whether GitHub refuses the issue without the required fields

---@param value octo.YamlValue?
---@return string
local function text_of(value)
  return type(value) == "string" and vim.trim(value) or ""
end

---@param value octo.YamlValue?
---@return octo.YamlValue[]
local function list_of(value)
  return type(value) == "table" and vim.islist(value) and value or {}
end

---@param value octo.YamlValue?
---@return table<string, octo.YamlValue>
local function map_of(value)
  return type(value) == "table" and value or {}
end

---@param value octo.YamlValue?
---@return boolean
local function is_true(value)
  return text_of(value):lower() == "true"
end

---@param label string
---@return string
local function heading(label)
  return "### " .. label
end

---The body of a field before it is filled in
---@param kind string
---@param attributes table<string, octo.YamlValue>
---@return string
local function initial_value(kind, attributes)
  local options = list_of(attributes.options)
  if kind == "checkboxes" then
    return table.concat(
      vim.tbl_map(function(option) ---@param option octo.YamlValue
        return "- [ ] " .. text_of(map_of(option).label)
      end, options),
      "\n"
    )
  elseif kind == "dropdown" then
    local default = tonumber(text_of(attributes.default))
    return default and text_of(options[default + 1]) or ""
  end
  local value = attributes.value
  value = type(value) == "string" and value:gsub("%s+$", "") or ""
  local language = text_of(attributes.render)
  if kind == "textarea" and language ~= "" then
    return string.format("```%s\n%s\n```", language, value)
  end
  return value
end

---@param kind string
---@param attributes table<string, octo.YamlValue>
---@return string[]
local function explain(kind, attributes)
  local lines = {} ---@type string[]
  local description = text_of(attributes.description)
  if description ~= "" then
    vim.list_extend(lines, vim.split(description, "\n"))
  end
  if kind == "dropdown" then
    local options = vim.tbl_map(text_of, list_of(attributes.options))
    lines[#lines + 1] = (is_true(attributes.multiple) and "Any of: " or "One of: ") .. table.concat(options, ", ")
  end
  local placeholder = text_of(attributes.placeholder)
  if placeholder ~= "" then
    local first = true
    for line in vim.gsplit(placeholder, "\n") do
      lines[#lines + 1] = (first and "e.g. " or "     ") .. line
      first = false
    end
  end
  return lines
end

---@param text string content of the form's file
---@return octo.IssueTemplate? template nil if it is not a form
---@return string? err
function M.parse(text)
  local data, err = yaml.parse(text)
  if not data then
    return nil, err
  end
  local form = map_of(data)
  local elements = list_of(form.body)
  if text_of(form.name) == "" or #elements == 0 then
    return nil, "a form needs a name and a body"
  end

  local fields = {} ---@type octo.IssueFormField[]
  local notes = {} ---@type octo.DraftNote[]
  local body = {} ---@type string[]
  local intro = {} ---@type string[] text shown above the next field

  for _, element in ipairs(elements) do
    element = map_of(element)
    local kind = text_of(element.type)
    local attributes = map_of(element.attributes)
    local validations = map_of(element.validations)
    local label = text_of(attributes.label):gsub("%s*\n%s*", " ")

    if kind == "markdown" then
      vim.list_extend(intro, vim.split(text_of(attributes.value), "\n"))
    elseif label ~= "" then
      local checks = {} ---@type string[]
      if kind == "checkboxes" then
        for _, option in ipairs(list_of(attributes.options)) do
          if is_true(map_of(option).required) then
            checks[#checks + 1] = text_of(map_of(option).label)
          end
        end
      end
      local required = is_true(validations.required) or #checks > 0
      fields[#fields + 1] = { label = label, required = required, checks = checks }

      notes[#notes + 1] = {
        line = #body + 1,
        above = intro,
        side = required and "required" or nil,
        below = explain(kind, attributes),
      }
      intro = {}

      vim.list_extend(body, { heading(label), "" })
      vim.list_extend(body, vim.split(initial_value(kind, attributes), "\n"))
      body[#body + 1] = ""
    end
  end
  if #fields == 0 then
    return nil, "the form has no fields"
  end
  if #intro > 0 then
    notes[#notes + 1] = { line = #body, below = intro }
  end

  local labels = type(form.labels) == "table" and vim.tbl_map(text_of, list_of(form.labels))
    or vim.split(text_of(form.labels), "%s*,%s*", { trimempty = true })

  return {
    name = text_of(form.name),
    about = text_of(form.description),
    title = type(form.title) == "string" and form.title or "",
    body = table.concat(body, "\n"),
    labels = {
      nodes = vim.tbl_map(function(name) ---@param name string
        return { name = name }
      end, labels),
    },
    form = { fields = fields, notes = notes, enforced = false },
  }
end

---Find the forms in the files of a repository's template folder
---@param entries { name: string, object: { text: string? }? }[]
---@param enforced boolean see `octo.IssueForm`
---@return octo.IssueTemplate[] templates
---@return string[] errors one per file that cannot be read
function M.from_files(entries, enforced)
  local templates = {} ---@type octo.IssueTemplate[]
  local errors = {} ---@type string[]
  for _, entry in ipairs(entries) do
    local text = entry.object and entry.object.text
    if text and entry.name:match "%.ya?ml$" and not entry.name:match "^config%.ya?ml$" then
      local template, err = M.parse(text)
      if template then
        template.form.enforced = enforced
        templates[#templates + 1] = template
      else
        errors[#errors + 1] = entry.name .. ": " .. err
      end
    end
  end
  return templates, errors
end

---@class octo.IssueFormSection
---@field from integer first line below the heading
---@field to integer last line

---Find the answers to the fields in the body of an issue
---@param form octo.IssueForm
---@param lines string[]
---@return table<string, octo.IssueFormSection> sections by label
local function find_sections(form, lines)
  local labels = {} ---@type table<string, string>
  for _, field in ipairs(form.fields) do
    labels[heading(field.label)] = field.label
  end

  local sections = {} ---@type table<string, octo.IssueFormSection>
  local current ---@type octo.IssueFormSection?
  local fence ---@type string?
  for i, line in ipairs(lines) do
    local label = not fence and labels[vim.trim(line)]
    if label and not sections[label] then
      current = { from = i + 1, to = i }
      sections[label] = current
    else
      local mark = line:match "^%s*(```+)" or line:match "^%s*(~~~+)"
      if not fence then
        fence = mark
      elseif mark and vim.startswith(mark, fence) and vim.trim(line) == mark then
        fence = nil
      end
      if current then
        current.to = i
      end
    end
  end
  return sections
end

---@param lines string[]
---@return boolean
local function is_empty(lines)
  local text = vim.trim(table.concat(lines, "\n"))
  return text == "" or text == NO_RESPONSE or text:match "^```[^\n`]*\n%s*```$" ~= nil
end

---Turn the body of a draft into what GitHub posts for the form
---@param form octo.IssueForm
---@param body string
---@return string? body nil if something required is missing
---@return string? err
function M.finish(form, body)
  local lines = vim.split(body, "\n")
  local sections = find_sections(form, lines)

  for _, field in ipairs(form.fields) do
    local section = sections[field.label]
    local answer = section and vim.list_slice(lines, section.from, section.to) or {}

    if form.enforced and field.required then
      if is_empty(answer) then
        return nil, string.format("'%s' is required", field.label)
      end
      for _, check in ipairs(field.checks) do
        local checked = vim.iter(answer):any(function(line) ---@param line string
          local mark, label = line:match "^%s*[-*+] %[(.)%]%s*(.*)$" ---@type string?, string?
          return mark ~= nil and label ~= nil and mark:lower() == "x" and vim.trim(label) == check
        end)
        if not checked then
          return nil, string.format("'%s' has to be checked", check)
        end
      end
    end
  end

  local out = {} ---@type string[]
  local empty = {} ---@type table<integer, integer> first to last line of the sections without an answer
  for _, section in pairs(sections) do
    if vim.trim(table.concat(lines, "\n", section.from, section.to)) == "" then
      empty[section.from] = section.to
    end
  end
  local i = 1
  while i <= #lines + 1 do
    if empty[i] then
      vim.list_extend(out, { "", NO_RESPONSE, "" })
      i = math.max(empty[i] + 1, i)
      empty[i] = nil
    end
    out[#out + 1] = lines[i]
    i = i + 1
  end
  return vim.trim(table.concat(out, "\n"))
end

return M
