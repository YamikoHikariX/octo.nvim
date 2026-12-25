---@diagnostic disable
local eq = assert.are.same

describe("save_issue:", function()
  local commands = require "octo.commands"
  local constants = require "octo.constants"
  local gh = require "octo.gh"
  local utils = require "octo.utils"

  local original = {}
  local title, choice, created

  before_each(function()
    original = {
      input = vim.fn.input,
      confirm = vim.fn.confirm,
      graphql = gh.api.graphql,
      get_repo_id = utils.get_repo_id,
      info = utils.info,
    }
    created = nil
    vim.fn.input = function()
      return title
    end
    vim.fn.confirm = function()
      return choice
    end
    gh.api.graphql = function(opts)
      created = opts.F.input
    end
    utils.get_repo_id = function()
      return "REPO_ID"
    end
    utils.info = function() end
  end)

  after_each(function()
    vim.fn.input = original.input
    vim.fn.confirm = original.confirm
    gh.api.graphql = original.graphql
    utils.get_repo_id = original.get_repo_id
    utils.info = original.info
  end)

  local function save(base_body)
    commands.save_issue { repo = "owner/repo", base_title = "", base_body = base_body or "" }
  end

  it("uses the current buffer as the body on Yes", function()
    title, choice = "A title", 1
    local bufnr = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "from the buffer" })
    vim.api.nvim_set_current_buf(bufnr)
    save()
    eq({ repositoryId = "REPO_ID", title = "A title", body = "from the buffer" }, created)
  end)

  it("creates the issue without a description on No", function()
    title, choice = "A title", 2
    save()
    eq({ repositoryId = "REPO_ID", title = "A title", body = constants.NO_BODY_MSG }, created)
  end)

  it("creates nothing on Cancel", function()
    title, choice = "A title", 3
    save()
    eq(nil, created)
  end)

  it("creates nothing when the prompt is dismissed", function()
    title, choice = "A title", 0
    save()
    eq(nil, created)
  end)

  it("creates nothing without a title", function()
    title, choice = "", 2
    save()
    eq(nil, created)
  end)

  it("creates nothing without a title when a template is used", function()
    title, choice = "", 2
    save "Template body"
    eq(nil, created)
  end)
end)
