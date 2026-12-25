---@diagnostic disable
local eq = assert.are.same

describe("new pull request:", function()
  local commands = require "octo.commands"
  local config = require "octo.config"
  local gh = require "octo.gh"
  local octo = require "octo"
  local utils = require "octo.utils"

  local stubbed = { "get_remote_name", "get_repo_info", "get_repo_templates", "get_repo_id", "remote_branch_exists" }
  local original, cwd, remote
  local created, opened, errors, infos, info, templates, select

  local function git(...)
    local result = vim.system({ "git", ... }, { text = true }):wait()
    assert(result.code == 0, result.stderr)
    return vim.trim(result.stdout)
  end

  local function pushed_branches()
    return vim.split(git("-C", remote, "for-each-ref", "--format=%(refname:short)", "refs/heads"), "\n")
  end

  before_each(function()
    original = {
      graphql = gh.api.graphql,
      get = gh.api.get,
      info = utils.info,
      error = utils.error,
      create_buffer = octo.create_buffer,
      select = vim.ui.select,
    }
    for _, name in ipairs(stubbed) do
      original[name] = utils[name]
    end
    created, opened, errors, infos = {}, {}, {}, {}
    info = { isFork = false, defaultBranchRef = { name = "main" } }
    templates = { pullRequestTemplates = {}, issueTemplates = {} }

    -- A repo whose remote is a folder, so that pushing works without a network
    cwd = vim.fn.getcwd()
    remote = vim.fn.tempname()
    local work = vim.fn.tempname()
    git("init", "-q", "--bare", remote)
    git("init", "-q", "-b", "main", work)
    vim.cmd.cd(work)
    git("config", "user.name", "tester")
    git("config", "user.email", "tester@example.com")
    git("config", "commit.gpgsign", "false")
    git("remote", "add", "origin", remote)
    git("commit", "-q", "--allow-empty", "-m", "first")
    git("push", "-q", "origin", "main")
    git("switch", "-q", "-c", "feature")
    git("commit", "-q", "--allow-empty", "-m", "Add a thing\n\nBecause of reasons\nand more")

    utils.get_remote_name = function()
      return "me/repo"
    end
    utils.get_repo_info = function()
      return info
    end
    utils.get_repo_templates = function()
      return templates
    end
    utils.get_repo_id = function(repo)
      return "ID_" .. repo
    end
    utils.remote_branch_exists = function(_, branch)
      return vim.tbl_contains(pushed_branches(), branch)
    end
    utils.info = function(msg)
      infos[#infos + 1] = msg
    end
    utils.error = function(msg)
      errors[#errors + 1] = msg
    end
    gh.api.get = function() end
    gh.api.graphql = function(opts)
      created[#created + 1] = opts.F.input
      opts.opts.cb('{"id": "PR_ID", "number": 7}', "", 0)
    end
    octo.create_buffer = function(kind, obj, repo)
      opened[#opened + 1] = { kind = kind, number = obj.number, repo = repo }
      vim.api.nvim_set_current_buf(vim.api.nvim_create_buf(true, false))
    end
  end)

  after_each(function()
    gh.api.graphql = original.graphql
    gh.api.get = original.get
    octo.create_buffer = original.create_buffer
    vim.ui.select = original.select
    utils.info = original.info
    utils.error = original.error
    for _, name in ipairs(stubbed) do
      utils[name] = original[name]
    end
    config.values.pull_requests.use_branch_name_as_title = false
    vim.cmd "silent! %bwipeout!"
    vim.cmd.cd(cwd)
  end)

  local function lines()
    return vim.api.nvim_buf_get_lines(0, 0, -1, false)
  end

  local function write()
    vim.cmd "write"
    vim.wait(50, function()
      return false
    end)
  end

  ---@param row integer
  ---@param text string
  local function set(row, text)
    vim.api.nvim_buf_set_lines(0, row - 1, row, false, { text })
    vim.api.nvim_exec_autocmds("TextChanged", { buffer = 0 })
  end

  local function hint()
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true })) do
      local rows = mark[4].virt_lines
      if rows and not mark[4].virt_lines_above then
        return rows[1][1][1]
      end
    end
  end

  it("starts from the last commit, and touches nothing", function()
    commands.create_pr "draft"
    eq({ "Add a thing", "feature", "main", "draft", "Because of reasons", "and more" }, lines())
    eq("octo://me/repo/pull/new", vim.api.nvim_buf_get_name(0))
    eq({ "main" }, pushed_branches())
    eq({}, created)
    eq(":w will first push 'feature' to origin", hint())
  end)

  it("starts from the template and the branch name", function()
    templates.pullRequestTemplates = { { body = "## What" } }
    config.values.pull_requests.use_branch_name_as_title = true
    commands.create_pr()
    eq({ "feature", "feature", "main", "ready", "## What" }, lines())
  end)

  it("pushes the branch and is created on write", function()
    commands.create_pr "draft"
    write()
    eq({}, errors)
    eq({ "feature", "main" }, pushed_branches())
    eq(git("rev-parse", "HEAD"), git("-C", remote, "rev-parse", "feature"))
    eq({
      {
        repositoryId = "ID_me/repo",
        baseRefName = "main",
        headRefName = "feature",
        title = "Add a thing",
        body = "Because of reasons\nand more",
        draft = true,
      },
    }, created)
    eq({ { kind = "pull", number = 7, repo = "me/repo" } }, opened)
  end)

  it("does not push a branch that is up to date", function()
    git("push", "-q", "origin", "feature")
    commands.create_pr()
    assert(vim.startswith(hint(), ":w creates this pull request"))
    write()
    eq({ "Created pull request #7 in me/repo" }, infos)
    eq(1, #created)
    eq(false, created[1].draft)
  end)

  it("pushes new commits of a branch that is there", function()
    git("push", "-q", "origin", "feature")
    git("commit", "-q", "--allow-empty", "-m", "later")
    commands.create_pr()
    eq(":w will first push 1 new commit on 'feature' to origin", hint())
    write()
    eq(git("rev-parse", "HEAD"), git("-C", remote, "rev-parse", "feature"))
    eq(1, #created)
  end)

  it("never overwrites commits on the remote", function()
    git("push", "-q", "origin", "feature")
    local theirs = git("rev-parse", "HEAD")
    git("commit", "-q", "--amend", "--allow-empty", "-m", "rewritten")
    commands.create_pr()
    write()
    eq(theirs, git("-C", remote, "rev-parse", "feature"))
    eq({}, created)
    assert(errors[1]:find("the push failed", 1, true))
  end)

  it("pushes nothing without commits, and takes those made while it is open", function()
    git("switch", "-q", "-c", "empty", "main")
    commands.create_pr "draft"
    write()
    eq({ "Could not create the pull request: 'empty' has no commits that 'main' does not have" }, errors)
    eq({ "main" }, pushed_branches())

    git("commit", "-q", "--allow-empty", "-m", "now there is one")
    write()
    eq({ "empty", "main" }, pushed_branches())
    eq(git("rev-parse", "HEAD"), git("-C", remote, "rev-parse", "empty"))
    eq(1, #created)
  end)

  it("pushes a commit made after GitHub refused the pull request", function()
    local graphql = gh.api.graphql
    gh.api.graphql = function(opts)
      opts.opts.cb("", "gh: No commits between main and feature", 1)
    end
    commands.create_pr "draft"
    write()
    eq({ "feature", "main" }, pushed_branches())
    eq({ "Could not create the pull request: gh: No commits between main and feature" }, errors)

    gh.api.graphql = graphql
    git("commit", "-q", "--allow-empty", "-m", "Test")
    vim.api.nvim_exec_autocmds("FocusGained", { buffer = 0 })
    eq(":w will first push 1 new commit on 'feature' to origin", hint())
    write()
    eq(git("rev-parse", "HEAD"), git("-C", remote, "rev-parse", "feature"))
    eq(1, #created)
  end)

  it("uses the edited fields, and the head as the name to push to", function()
    commands.create_pr "draft"
    set(1, "Better title")
    set(2, "other-name")
    set(3, "develop")
    set(4, "Ready")
    write()
    eq({ "main", "other-name" }, pushed_branches())
    eq("Better title", created[1].title)
    eq("develop", created[1].baseRefName)
    eq("other-name", created[1].headRefName)
    eq(false, created[1].draft)
  end)

  it("does not push under another name when the branch is there", function()
    git("push", "-q", "origin", "feature")
    commands.create_pr "draft"
    set(2, "featrue")
    write()
    eq({ "feature", "main" }, pushed_branches())
    eq({}, created)
    eq({ "Could not create the pull request: there is no branch 'featrue' in me/repo" }, errors)
  end)

  it("is not created when the push fails", function()
    commands.create_pr "draft"
    git("remote", "set-url", "origin", remote .. "-gone")
    write()
    eq({}, created)
    assert(errors[1]:find("the push failed", 1, true))
    eq(true, vim.bo.modified)
    eq("Add a thing", lines()[1])

    git("remote", "set-url", "origin", remote)
    write()
    eq(1, #created)
  end)

  for name, change in pairs {
    ["without a title"] = { 1, "", "the title is empty" },
    ["without a base"] = { 3, "", "the branch to merge into is empty" },
    ["without a head"] = { 2, "", "the branch to merge from is empty" },
    ["with an unknown status"] = { 4, "later", "the status is neither draft nor ready" },
  } do
    it("is neither pushed nor created " .. name, function()
      commands.create_pr "draft"
      set(change[1], change[2])
      write()
      eq({ "main" }, pushed_branches())
      eq({}, created)
      eq({ "Could not create the pull request: " .. change[3] }, errors)
    end)
  end

  it("needs a branch", function()
    git("switch", "-q", "--detach")
    commands.create_pr()
    eq({ "Not on a branch" }, errors)
    eq("", vim.api.nvim_buf_get_name(0))
  end)

  describe("from a fork", function()
    before_each(function()
      info.isFork = true
      info.parent = { nameWithOwner = "them/repo" }
    end)

    it("can go to the parent", function()
      vim.ui.select = function(items, _, cb)
        eq({ "them/repo", "me/repo" }, items)
        cb "them/repo"
      end
      commands.create_pr()
      eq("octo://them/repo/pull/new", vim.api.nvim_buf_get_name(0))
      write()
      eq("ID_them/repo", created[1].repositoryId)
      eq("me:feature", created[1].headRefName)
      eq({ "feature", "main" }, pushed_branches())
      eq("them/repo", opened[1].repo)
    end)

    it("opens nothing when the choice is cancelled", function()
      vim.ui.select = function(_, _, cb)
        cb(nil)
      end
      commands.create_pr()
      eq("", vim.api.nvim_buf_get_name(0))
    end)
  end)

  it("completes branches and the status", function()
    require("octo.completion").setup()
    commands.create_pr "draft"
    vim.api.nvim_win_set_cursor(0, { 3, 0 })
    eq(0, octo_omnifunc(1, ""))
    eq({ { word = "main" } }, octo_omnifunc(0, "ma"))
    vim.api.nvim_win_set_cursor(0, { 4, 0 })
    eq({ { word = "ready" } }, octo_omnifunc(0, "re"))
  end)
end)
