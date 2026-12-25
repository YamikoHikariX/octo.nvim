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

  ---@param keys string
  local function type_keys(keys)
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "xt", false)
    -- Nothing triggers it while a script runs
    vim.api.nvim_exec_autocmds("TextChanged", { buffer = 0 })
  end

  ---What is shown in front of the lines
  local function names()
    local result = {}
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true })) do
      local details = mark[4]
      if details.virt_text_pos == "inline" then
        result[mark[2] + 1] = vim.trim(details.virt_text[1][1])
      end
    end
    return result
  end

  ---The first lines of the window as they are drawn
  ---@param count integer
  local function screen(count)
    vim.cmd "redraw!"
    local rows = {}
    for row = 1, count do
      local cells = {}
      for col = 1, 59 do
        cells[col] = vim.fn.screenstring(vim.fn.win_screenpos(0)[1] + row - 1, col)
      end
      rows[row] = vim.trim(table.concat(cells))
    end
    return rows
  end

  describe("fields", function()
    before_each(function()
      commands.draft_issue { repo = "owner/repo", title = "A title", labels = { "bug" }, body = "The body" }
    end)

    it("look like those of an issue that exists", function()
      vim.o.columns, vim.o.lines = 60, 16
      vim.api.nvim_buf_set_lines(0, 2, -1, false, { "one", "two" })
      vim.api.nvim_exec_autocmds("TextChanged", { buffer = 0 })
      local shown = screen(8)
      assert(shown[1]:find "^%[  A title .*Pending")
      eq({
        "",
        "Repo:  owner/repo",
        "[  Labels: bug",
        ":w creates this issue, :bd! discards it",
        "",
        "┌╴ one",
        "└╴ two",
      }, vim.list_slice(shown, 2))

      vim.cmd "silent %delete _"
      vim.api.nvim_exec_autocmds("TextChanged", { buffer = 0 })
      shown = screen(7)
      assert(shown[1]:find "^%[  +No title .*Pending")
      assert(shown[4]:find "^%[  Labels: +None yet$")
      assert(shown[7]:find "^%[  +No description provided")
    end)

    it("are named next to the text", function()
      eq({ "A title", "bug", "The body" }, lines())
      eq({ [2] = "Labels:" }, names())
    end)

    for name, case in pairs {
      ["a deleted title"] = { "ggdd", { "", "bug", "The body" } },
      ["deleted labels"] = { "2Gdd", { "A title", "", "The body" } },
      ["both deleted"] = { "ggdj", { "", "", "The body" } },
      ["everything deleted"] = { "ggdG", { "", "", "" } },
      ["a deleted description"] = { "3GdG", { "A title", "bug", "" } },
      ["joined fields"] = { "ggJ", { "A title bug", "", "The body" } },
      ["labels joined with the description"] = { "2GJ", { "A title", "bug The body", "" } },
    } do
      it("survive " .. name, function()
        type_keys(case[1])
        eq(case[2], lines())
        eq({ [2] = "Labels:" }, names())
        type_keys "u"
        eq({ "A title", "bug", "The body" }, lines())
        eq({ [2] = "Labels:" }, names())
        eq(false, vim.bo.modified)
        type_keys "<C-r>"
        eq(case[2], lines())
        eq({ [2] = "Labels:" }, names())
      end)
    end

    it("take over a line that replaces them", function()
      type_keys "3GyyggVp"
      eq({ "The body", "bug", "The body" }, lines())
      type_keys "3Gyy2GVp"
      eq({ "The body", "The body", "The body" }, lines())
      eq({ [2] = "Labels:" }, names())
      vim.api.nvim_buf_set_lines(0, 1, 2, false, { "To Do" })
      type_keys "gg0iMy <Esc>"
      eq({ "My The body", "To Do", "The body" }, lines())
      eq({ [2] = "Labels:" }, names())
      vim.cmd "%s/body/text/"
      type_keys "ggguu"
      vim.cmd "write"
      flush()
      eq("my the text", created[1].title)
      eq({ "ID_To Do" }, created[1].labelIds)
      eq("The text", created[1].body)
    end)

    it("can be written on several lines", function()
      type_keys "ggomore<Esc>"
      eq({ [3] = "Labels:" }, names())
      type_keys "ggOfirst<Esc>"
      eq({ [4] = "Labels:" }, names())
      vim.cmd "write"
      flush()
      eq("first A title more", created[1].title)
      eq({ "ID_bug" }, created[1].labelIds)
      eq("The body", created[1].body)
    end)

    it("send the description as it is written", function()
      type_keys "2Go    code<CR><Esc>"
      vim.cmd "write"
      flush()
      eq("    code\n\nThe body", created[1].body)
    end)

    it("let undo go through the changes of a macro", function()
      type_keys "ggddkP"
      type_keys "u"
      type_keys "u"
      eq({ "A title", "bug", "The body" }, lines())
      eq({ [2] = "Labels:" }, names())
      type_keys "<C-r>"
      type_keys "<C-r>"
      eq({ [2] = "Labels:" }, names())
    end)

    it("do not let undo go back to an empty buffer", function()
      type_keys "uuu"
      eq({ "A title", "bug", "The body" }, lines())
    end)
  end)

  describe("label completion", function()
    ---@param line string
    local function complete(line)
      commands.draft_issue { repo = "owner/repo" }
      vim.api.nvim_buf_set_lines(0, 1, 2, false, { line })
      vim.api.nvim_exec_autocmds("TextChanged", { buffer = 0 })
      -- Insert mode can be behind the last character
      vim.wo.virtualedit = "onemore"
      vim.api.nvim_win_set_cursor(0, { 2, #line })
      local start = octo_omnifunc(1, "")
      return start,
        vim.tbl_map(function(item)
          return item.word
        end, octo_omnifunc(0, line:sub(start + 1)))
    end

    before_each(function()
      require("octo.completion").setup()
      gh.api.get = function(opts)
        if opts[1]:match "/labels" then
          opts.opts.cb("bug\nTo Do\nTo Review\n", "", 0)
        end
      end
    end)

    it("offers the labels of the repo", function()
      local start, words = complete ""
      eq(0, start)
      eq({ "bug", "To Do", "To Review" }, words)
    end)

    it("completes names with spaces after a comma", function()
      local start, words = complete "bug, to d"
      eq(5, start)
      eq({ "To Do" }, words)
    end)

    it("leaves out labels that are already there", function()
      local _, words = complete "bug, To Do, "
      eq({ "To Review" }, words)
    end)

    it("is not offered elsewhere", function()
      commands.draft_issue { repo = "owner/repo" }
      eq(-2, octo_omnifunc(1, ""))
      vim.api.nvim_win_set_cursor(0, { 3, 0 })
      eq(-2, octo_omnifunc(1, ""))
    end)
  end)

  describe("new issue", function()
    it("prefills the title, labels and body", function()
      commands.draft_issue { repo = "owner/repo", title = "Bug: ", labels = { "bug", "To Do" }, body = "one\r\ntwo" }
      eq({ "Bug: ", "bug, To Do", "one", "two" }, lines())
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
      local namespace = vim.api.nvim_get_namespaces().octo_draft
      for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, namespace, 0, -1, { details = true })) do
        for _, line in ipairs(mark[4].virt_lines or {}) do
          notes[#notes + 1] = { row = mark[2], text = line[1][1] }
        end
      end
      eq({ { row = 2, text = "A link" } }, notes)
      eq("### Ref", lines()[3])
      vim.cmd "write"
      flush()
      eq("### Ref\n\n_No response_", created[1].body)
    end)

    it("draws the notes of an issue form as a part of the description", function()
      vim.o.columns, vim.o.lines = 60, 20
      commands.draft_issue {
        repo = "owner/repo",
        title = "A title",
        body = "### One\n\n### Two\n",
        form = { notes = { { line = 1, above = { "Intro" }, below = { "a", "b" } }, { line = 3, below = { "c" } } } },
      }
      eq({
        ":w creates this issue, :bd! discards it",
        "",
        "Intro",
        "┌╴ ### One",
        "│  a",
        "│  b",
        "│",
        "│  ### Two",
        "│  c",
        "└╴",
      }, vim.list_slice(screen(14), 5))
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

    for _, command in ipairs { "bdelete!", "bwipeout!", "quit!", "bunload!" } do
      it("is gone after :" .. command, function()
        vim.cmd "vsplit"
        commands.draft_issue { repo = "owner/repo", title = "A title" }
        local bufnr = vim.api.nvim_get_current_buf()
        vim.api.nvim_buf_set_lines(bufnr, 0, 1, false, { "Changed" })
        vim.cmd(command)
        flush()
        eq(false, vim.api.nvim_buf_is_valid(bufnr))
        eq(nil, draft.get(bufnr))
        eq({}, created)
      end)
    end

    it("stays when its window shows something else", function()
      commands.draft_issue { repo = "owner/repo", title = "A title" }
      local bufnr = vim.api.nvim_get_current_buf()
      vim.api.nvim_buf_set_lines(bufnr, 0, 1, false, { "Changed" })
      vim.o.hidden = true
      vim.cmd "enew"
      flush()
      vim.cmd("buffer " .. bufnr)
      eq("Changed", lines()[1])
    end)

    it("goes back to the initial text on :edit!", function()
      commands.draft_issue { repo = "owner/repo", title = "A title", body = "The body" }
      vim.api.nvim_buf_set_lines(0, 0, -1, false, { "changed" })
      vim.cmd "edit!"
      flush()
      eq({ "A title", "", "The body" }, lines())
      eq(false, vim.bo.modified)
    end)

    it("gets its own name when another one is open", function()
      commands.draft_issue { repo = "owner/repo" }
      commands.draft_issue { repo = "owner/repo" }
      eq("octo://owner/repo/issue/new-2", vim.api.nvim_buf_get_name(0))
    end)
  end)
end)
