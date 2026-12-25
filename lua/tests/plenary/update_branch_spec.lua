---@diagnostic disable
local eq = assert.are.same

describe("update the branch of a pull request:", function()
  local commands = require "octo.commands"
  local gh = require "octo.gh"
  local octo = require "octo"
  local utils = require "octo.utils"
  local writers = require "octo.ui.writers"

  local original, bufnr, request, reloaded, redrawn, infos, errors

  before_each(function()
    original = {
      pr = gh.pr,
      load_buffer = octo.load_buffer,
      write_state = writers.write_state,
      get_current_buffer = utils.get_current_buffer,
      info = utils.info,
      error = utils.error,
    }
    reloaded, redrawn, infos, errors = 0, 0, {}, {}
    bufnr = vim.api.nvim_create_buf(true, false)
    local buffer = {
      bufnr = bufnr,
      isPullRequest = function()
        return true
      end,
      pullRequest = function()
        return { number = 42, baseRepository = { nameWithOwner = "owner/repo" } }
      end,
    }
    octo_buffers = octo_buffers or {}
    octo_buffers[bufnr] = buffer
    utils.get_current_buffer = function()
      return buffer
    end
    gh.pr = {
      update_branch = function(opts)
        request = opts
      end,
    }
    octo.load_buffer = function(opts)
      eq(bufnr, opts.bufnr)
      reloaded = reloaded + 1
    end
    writers.write_state = function()
      redrawn = redrawn + 1
    end
    utils.info = function(msg)
      infos[#infos + 1] = msg
    end
    utils.error = function(msg)
      errors[#errors + 1] = msg
    end
    commands.setup()
    commands.commands.pr.update()
  end)

  after_each(function()
    gh.pr = original.pr
    octo.load_buffer = original.load_buffer
    writers.write_state = original.write_state
    utils.get_current_buffer = original.get_current_buffer
    utils.info = original.info
    utils.error = original.error
    octo_buffers[bufnr] = nil
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("reloads the buffer", function()
    eq({ 42, "owner/repo" }, { request[1], request.repo })
    eq(0, reloaded)
    request.opts.cb("PR branch updated", "", 0)
    eq({ "PR branch updated" }, infos)
    eq(1, reloaded)
  end)

  it("keeps unsaved edits", function()
    vim.bo[bufnr].modified = true
    request.opts.cb("PR branch updated", "", 0)
    eq(0, reloaded)
    eq(1, redrawn)
  end)

  it("only tells what went wrong when it fails", function()
    request.opts.cb("", "Cannot update PR branch due to conflicts", 1)
    eq({ "Cannot update PR branch due to conflicts" }, errors)
    eq({ 0, {} }, { reloaded, infos })
  end)
end)
