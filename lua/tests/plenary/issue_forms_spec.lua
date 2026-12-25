---@diagnostic disable
local forms = require "octo.issue_forms"
local eq = assert.are.same

local FORM = [[
name: Bug
description: Report a bug
title: "Bug: "
labels: bug, To Do
body:
  - type: markdown
    attributes:
      value: Thanks!
  - type: input
    attributes:
      label: Version
      description: Which one?
      placeholder: "1.0"
    validations:
      required: true
  - type: textarea
    attributes:
      label: Logs
      render: shell
  - type: dropdown
    attributes:
      label: System
      options: [macOS, Linux]
      default: 1
  - type: checkboxes
    attributes:
      label: Checks
      options:
        - label: I searched
          required: true
        - label: I would help
  - type: textarea
    attributes:
      label: More
]]

local function lines(...)
  return table.concat({ ... }, "\n")
end

describe("issue forms:", function()
  local template
  before_each(function()
    template = assert(forms.parse(FORM))
  end)

  it("become a template", function()
    eq("Bug", template.name)
    eq("Report a bug", template.about)
    eq("Bug: ", template.title)
    eq({ { name = "bug" }, { name = "To Do" } }, template.labels.nodes)
    eq(
      lines(
        "### Version",
        "",
        "",
        "",
        "### Logs",
        "",
        "```shell",
        "",
        "```",
        "",
        "### System",
        "",
        "Linux",
        "",
        "### Checks",
        "",
        "- [ ] I searched",
        "- [ ] I would help",
        "",
        "### More",
        "",
        "",
        ""
      ),
      template.body
    )
  end)

  it("explain their fields next to the text", function()
    eq(
      { line = 1, above = { "Thanks!" }, side = "required", below = { "Which one?", "e.g. 1.0" } },
      template.form.notes[1]
    )
    eq({ line = 11, above = {}, below = { "One of: macOS, Linux" } }, template.form.notes[3])
  end)

  it("accept labels as a list", function()
    template = forms.parse "name: a\nlabels: [x, y]\nbody:\n  - type: input\n    attributes:\n      label: b\n"
    eq({ { name = "x" }, { name = "y" } }, template.labels.nodes)
  end)

  it("are posted with a mark for empty answers", function()
    eq(
      lines("### Version", "", "1.2", "", "### More", "", "_No response_"),
      forms.finish(template.form, lines("### Version", "", "1.2", "", "### More", ""))
    )
  end)

  it("leave the user's own headings and code alone", function()
    local body = lines("### Version", "", "1.2", "### Mine", "```", "### More", "", "```")
    eq(body, forms.finish(template.form, body))
  end)

  it("insist on required answers only where GitHub does", function()
    assert(forms.finish(template.form, template.body))

    template.form.enforced = true
    local _, err = forms.finish(template.form, template.body)
    eq("'Version' is required", err)

    local body = template.body:gsub("### Version\n", "%0\n1.2\n")
    _, err = forms.finish(template.form, body)
    eq("'I searched' has to be checked", err)

    body = body:gsub("%[ %] I searched", "[x] I searched")
    assert(forms.finish(template.form, body))
  end)

  it("are found among the files of the template folder", function()
    local templates, errors = forms.from_files({
      { name = "bug.yml", object = { text = FORM } },
      { name = "broken.yaml", object = { text = "name: [a" } },
      { name = "config.yml", object = { text = "blank_issues_enabled: false" } },
      { name = "task.md", object = { text = "---\nname: Task\n---" } },
      { name = "folder", object = {} },
    }, true)
    eq(1, #templates)
    eq(true, templates[1].form.enforced)
    eq({ "broken.yaml: line 1: a list is not closed" }, errors)
  end)
end)
