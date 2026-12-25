---@diagnostic disable
local eq = assert.are.same

describe("gh without an answer:", function()
  local commands = require "octo.commands"
  local discussions = require "octo.discussions"
  local gh = require "octo.gh"
  local utils = require "octo.utils"

  local original, errors, answer, count

  before_each(function()
    original = { graphql = gh.api.graphql, error = utils.error, get_remote_name = utils.get_remote_name }
    errors = {}
    count = 0
    answer = { "", "gh: please run gh auth login" }
    gh.api.graphql = function()
      count = count + 1
      return answer[1], answer[2]
    end
    utils.error = function(msg)
      errors[#errors + 1] = msg
    end
    utils.get_remote_name = function()
      return "owner/empty-answer"
    end
  end)

  after_each(function()
    gh.api.graphql = original.graphql
    utils.error = original.error
    utils.get_remote_name = original.get_remote_name
  end)

  for name, create in pairs {
    ["an issue"] = { "templates", commands.create_issue },
    ["a pull request"] = { "info", commands.create_pr },
    ["a discussion"] = {
      "info",
      function()
        discussions.create { repo = "owner/empty-answer" }
      end,
    },
  } do
    it("tells why " .. name .. " cannot be created, and stops", function()
      create[2]()
      eq({ "Failed to get repo " .. create[1] .. ": gh: please run gh auth login" }, errors)
      eq(1, count)
    end)
  end

  it("is not remembered", function()
    utils.get_repo_info "owner/empty-answer"
    answer = { '{"id": "R_1"}', "" }
    eq("R_1", utils.get_repo_info("owner/empty-answer").id)
  end)

  it("treats a missing repo the same way", function()
    answer = { "null", "gh: Could not resolve to a Repository" }
    eq(nil, (utils.get_repo_info "owner/missing"))
    eq(nil, (utils.get_repo_templates "owner/missing"))
    eq(2, #errors)
  end)
end)
