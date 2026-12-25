---@diagnostic disable
local yaml = require "octo.yaml"
local eq = assert.are.same

local function lines(...)
  return table.concat({ ... }, "\n")
end

describe("yaml:", function()
  it("reads nested collections", function()
    eq(
      { name = "Bug", empty = "", body = { { type = "input", attributes = { label = "A: b" } }, "c" } },
      yaml.parse(lines(
        "---",
        "# comment",
        "name: Bug # comment",
        "empty:",
        "body:", -- the list is on the level of its key
        "- type: input",
        "  attributes:",
        "    label: 'A: b'",
        "",
        "- c",
        "..."
      ))
    )
  end)

  it("keeps scalars as they are written", function()
    eq(
      { "3.10", "true", "https://a.b/c#d", "it's", 'a "b"\tс' },
      yaml.parse(lines("- 3.10", "- true", "- https://a.b/c#d", "- 'it''s'", [[- "a \"b\"\t\u0441"]]))
    )
  end)

  it("reads flow collections", function()
    eq(
      { a = { "x", "y, z", { k = "v" } }, b = {} },
      yaml.parse(lines("a: [x, 'y, z', # comment", "  { k: v },", "]", "b: []"))
    )
  end)

  it("reads block scalars", function()
    eq(
      {
        literal = "one\n  two\n\n# three\n",
        folded = "one two\nthree\n  four\nfive",
        kept = "one\n\n",
        last = "1",
      },
      yaml.parse(
        lines(
          "literal: |",
          "  one",
          "    two",
          "",
          "  # three",
          "",
          "folded: >-",
          "  one",
          "  two",
          "",
          "  three",
          "    four",
          "  five",
          "kept: |+",
          "  one",
          "",
          "last: 1"
        )
      )
    )
  end)

  it("folds scalars that go on over the next lines", function()
    eq(
      { a = "one two\nthree", b = "four five" },
      yaml.parse(lines("a: one", "  two", "", "  three", 'b: "four', '  five"'))
    )
  end)

  it("refuses what it cannot read", function()
    for _, text in ipairs { "a: *b", "a: 'b", "a: [b", "a:\n  b: 1\n c: 2", "a: 1\na: 2", "a: 1\nb" } do
      local value, err = yaml.parse(text)
      eq(nil, value)
      eq("string", type(err))
    end
  end)
end)
