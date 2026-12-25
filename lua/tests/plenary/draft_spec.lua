---@diagnostic disable
local eq = assert.are.same

describe("draft:", function()
  local commands = require "octo.commands"
  local draft = require "octo.draft"
  local gh = require "octo.gh"
  local octo = require "octo"
  local queries = require "octo.gh.queries"
  local utils = require "octo.utils"

  local original
  local created, opened, errors, answer

  before_each(function()
    original = {
      graphql = gh.api.graphql,
      get = gh.api.get,
      get_repo_id = utils.get_repo_id,
      info = utils.info,
      error = utils.error,
      create_buffer = octo.create_buffer,
    }
    created, opened, errors = {}, {}, {}
    answer = { '{"id": "ISSUE_ID", "number": 7}', "", 0 }

    gh.api.get = function() end
    gh.api.graphql = function(opts)
      if opts.query == queries.repo_label then
        return opts.f.label ~= "nope" and "ID_" .. opts.f.label or "", ""
      end
      created[#created + 1] = opts.F.input
      if answer then
        opts.opts.cb(unpack(answer))
      end
    end
    utils.get_repo_id = function()
      return "REPO_ID"
    end
    utils.info = function() end
    utils.error = function(msg)
      errors[#errors + 1] = msg
    end
    octo.create_buffer = function(kind, obj, repo)
      opened[#opened + 1] = { kind = kind, number = obj.number, repo = repo }
      vim.api.nvim_set_current_buf(vim.api.nvim_create_buf(true, false))
    end
    vim.cmd "silent! only"
    vim.cmd "enew!"
  end)

  after_each(function()
    gh.api.graphql = original.graphql
    gh.api.get = original.get
    utils.get_repo_id = original.get_repo_id
    utils.info = original.info
    utils.error = original.error
    octo.create_buffer = original.create_buffer
    vim.cmd "silent! %bwipeout!"
  end)

  local function lines()
    return vim.api.nvim_buf_get_lines(0, 0, -1, false)
  end

  local function flush()
    vim.wait(50, function()
      return false
    end)
  end

  describe("parse", function()
    local fields = { { name = "title" }, { name = "labels" } }

    it("reads the header and the body", function()
      local values, body = draft.parse({ "---", "title: a: b", "labels:", "---", "", "one", "---", "two", "" }, fields)
      eq({ title = "a: b", labels = "" }, values)
      eq("one\n---\ntwo", body)
    end)

    it("keeps the indent of the first body line", function()
      local _, body = draft.parse({ "---", "---", "", "    code", "" }, fields)
      eq("    code", body)
    end)

    it("refuses a broken header", function()
      eq(nil, (draft.parse({ "title: a", "---" }, fields)))
      eq(nil, (draft.parse({ "---", "title: a" }, fields)))
      eq(nil, (draft.parse({ "---", "just text", "---" }, fields)))
      eq(nil, (draft.parse({ "---", "titel: a", "---" }, fields)))
    end)
  end)

  describe("new issue", function()
    it("prefills the title, labels and body", function()
      commands.draft_issue { repo = "owner/repo", title = "Bug: ", labels = { "bug", "To Do" }, body = "one\r\ntwo" }
      eq({ "---", "title: Bug: ", "labels: bug, To Do", "---", "", "one", "two" }, lines())
      eq("octo://owner/repo/issue/new", vim.api.nvim_buf_get_name(0))
      eq(false, vim.bo.modified)
      eq({}, created)
    end)

    it("is created on write and replaced by the issue", function()
      commands.draft_issue { repo = "owner/repo", title = "A title", labels = { "bug", "To Do" }, body = "The body" }
      local bufnr = vim.api.nvim_get_current_buf()
      vim.cmd "write"
      flush()
      eq({
        { repositoryId = "REPO_ID", title = "A title", body = "The body", labelIds = { "ID_bug", "ID_To Do" } },
      }, created)
      eq({ { kind = "issue", number = 7, repo = "owner/repo" } }, opened)
      eq(false, vim.api.nvim_buf_is_valid(bufnr))
      eq(nil, draft.get(bufnr))
    end)

    it("shows the notes of an issue form without sending them", function()
      local template = assert(
        require("octo.issue_forms").parse "name: a\nbody:\n  - type: input\n    attributes:\n      label: Ref\n      description: A link\n"
      )
      commands.draft_issue { repo = "owner/repo", title = "A title", body = template.body, form = template.form }
      local notes = {}
      for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true })) do
        for _, line in ipairs(mark[4].virt_lines or {}) do
          notes[#notes + 1] = { row = mark[2], text = line[1][1] }
        end
      end
      eq({ { row = 5, text = "A link" } }, notes)
      eq("### Ref", lines()[6])
      vim.cmd "write"
      flush()
      eq("### Ref\n\n_No response_", created[1].body)
    end)

    it("is not created without a title", function()
      commands.draft_issue { repo = "owner/repo", body = "The body" }
      vim.cmd "write"
      flush()
      eq({}, created)
      eq(1, #errors)
      eq(true, vim.bo.modified)
      eq(true, vim.bo.modifiable)
    end)

    it("is not created with an unknown label", function()
      commands.draft_issue { repo = "owner/repo", title = "A title", labels = { "nope" } }
      vim.cmd "write"
      flush()
      eq({}, created)
      eq("Could not create the issue: there is no label named 'nope'", errors[1])
    end)

    it("keeps the text when GitHub refuses it, and can be written again", function()
      commands.draft_issue { repo = "owner/repo", title = "A title", body = "The body" }
      answer = { "", "HTTP 502", 1 }
      vim.cmd "write"
      flush()
      eq("Could not create the issue: HTTP 502", errors[1])
      eq("The body", lines()[#lines()])
      eq(true, vim.bo.modified)
      eq({}, opened)

      answer = { '{"id": "ISSUE_ID", "number": 8}', "", 0 }
      vim.cmd "write"
      flush()
      eq(2, #created)
      eq(8, opened[1].number)
    end)

    it("counts as created when gh also reports an error", function()
      commands.draft_issue { repo = "owner/repo", title = "A title" }
      answer = { '{"id": "ISSUE_ID", "number": 9}', "some fields are not accessible", 1 }
      vim.cmd "write"
      flush()
      eq({}, errors)
      eq(9, opened[1].number)
    end)

    it("is not created twice while GitHub has not answered", function()
      local config = require "octo.config"
      local timeout = config.values.timeout
      config.values.timeout = 20
      commands.draft_issue { repo = "owner/repo", title = "A title" }
      answer = nil
      vim.cmd "write"
      vim.cmd "write"
      config.values.timeout = timeout
      eq(1, #created)
      eq(true, vim.bo.modified)
    end)

    it("closes the window on :wq without showing the issue", function()
      vim.cmd "vsplit"
      commands.draft_issue { repo = "owner/repo", title = "A title" }
      local bufnr = vim.api.nvim_get_current_buf()
      vim.cmd "wq"
      flush()
      eq(1, #created)
      eq({}, opened)
      eq(1, #vim.api.nvim_list_wins())
      eq(false, vim.api.nvim_buf_is_valid(bufnr))
    end)

    it("shows the issue when GitHub answers late", function()
      local config = require "octo.config"
      local timeout = config.values.timeout
      config.values.timeout = 20
      local reply
      gh.api.graphql = function(opts)
        reply = opts.opts.cb
      end
      commands.draft_issue { repo = "owner/repo", title = "A title" }
      vim.cmd "write"
      config.values.timeout = timeout
      eq({}, opened)
      reply('{"id": "ISSUE_ID", "number": 7}', "", 0)
      flush()
      eq(7, opened[1].number)
    end)

    it("goes back to the initial text on :edit!", function()
      commands.draft_issue { repo = "owner/repo", title = "A title", body = "The body" }
      vim.api.nvim_buf_set_lines(0, 0, -1, false, { "changed" })
      vim.cmd "edit!"
      eq({ "---", "title: A title", "labels: ", "---", "", "The body" }, lines())
      eq(false, vim.bo.modified)
    end)

    it("gets its own name when another one is open", function()
      commands.draft_issue { repo = "owner/repo" }
      commands.draft_issue { repo = "owner/repo" }
      eq("octo://owner/repo/issue/new-2", vim.api.nvim_buf_get_name(0))
    end)
  end)
end)
