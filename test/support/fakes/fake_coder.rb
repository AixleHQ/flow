# frozen_string_literal: true

# A Coder deployment in memory, behind WebMock: the REST calls the Coder services make
# (`Coder::Infrastructure::Api`) are answered from a table of workspaces, so a test sees
# the traffic and moves a build along by hand. It is the one canonical fake of the Coder
# API for the runner tests; test/services/coder/infrastructure/api_test.rb is the contract
# of the paths it answers.
#
#   coder = FakeCoder.new(integration)             # stubs the endpoints, with a default template "pool"
#   coder.add("pool-1")                            # a free workspace of the pool, running
#   coder.finish_build("pool-abc")                 # the build in flight succeeds, its agent connects
#   coder.finish_delete("pool-abc")                # the delete build succeeds: Coder no longer knows it
#   coder.refuse(:delete, 500, "boom")             # the next delete requests answer with this
#   coder.add("pool-1", deadline: 30.minutes.from_now)   # with an autostop deadline (none by default: manual shutdown)
#   coder.extended                                 # [name, deadline] of each extend request
#   coder.created / coder.deleted                  # the names the platform asked for
#
# `FakeCoderSsh` is the SSH boundary of the same machine.
class FakeCoder
  include WebMock::API

  JSON_HEADERS = { "Content-Type" => "application/json" }.freeze

  attr_reader :workspaces, :created, :deleted, :extended

  def initialize(integration)
    @integration = integration
    @base = integration.coder_url
    @workspaces = {}
    @created = []
    @deleted = []
    @extended = []
    @refusals = {}
    @sequence = 0
    integration.update!(settings: integration.settings.merge("default_template" => "pool", "machine_prefix" => "pool"))
    install!
  end

  def add(name, transition: "start", job: "succeeded", agent: "connected", deadline: nil, max_deadline: nil)
    @workspaces[name] = { "id" => "id-#{name}", "name" => name,
                          "latest_build" => new_build(transition, job, agent).merge(
                            "deadline" => deadline&.utc&.iso8601, "max_deadline" => max_deadline&.utc&.iso8601
                          ).compact }
  end

  def finish_build(name)
    workspace = @workspaces.fetch(name)
    workspace["latest_build"] = new_build("start", "succeeded", "connected")
  end

  def finish_delete(name)
    @workspaces.delete(name)
  end

  def refuse(action, status, message)
    @refusals[action] = [ status, message ]
  end

  def allow(action)
    @refusals.delete(action)
  end

  private

  def new_build(transition, job, agent)
    @sequence += 1
    { "id" => "build-#{@sequence}", "transition" => transition, "job" => { "status" => job },
      "resources" => agent ? [ { "agents" => [ { "status" => agent } ] } ] : [] }
  end

  def install!
    stub_request(:get, %r{\A#{Regexp.escape(@base)}/api/v2/workspaces\?q=}).to_return { json({ workspaces: @workspaces.values }) }
    stub_request(:get, "#{@base}/api/v2/templates").to_return { json([ { id: "t1", name: "pool" } ]) }
    stub_request(:get, %r{\A#{Regexp.escape(@base)}/api/v2/users/me/workspace/}).to_return do |request|
      workspace = @workspaces[File.basename(request.uri.path)]
      workspace ? json(workspace) : { status: 404, body: "{}", headers: JSON_HEADERS }
    end
    stub_request(:put, %r{\A#{Regexp.escape(@base)}/api/v2/workspaces/[^/]+/extend\z}).to_return do |request|
      workspace = @workspaces.values.find { |candidate| candidate["id"] == request.uri.path.split("/")[-2] }
      next { status: 404, body: "{}", headers: JSON_HEADERS } unless workspace

      refused(:extend) || extend_deadline(workspace, JSON.parse(request.body).fetch("deadline"))
    end
    stub_request(:post, %r{\A#{Regexp.escape(@base)}/api/v2/users/[^/]+/workspaces\z}).to_return do |request|
      refused(:create) || create(JSON.parse(request.body).fetch("name"))
    end
    stub_request(:post, %r{\A#{Regexp.escape(@base)}/api/v2/workspaces/[^/]+/builds\z}).to_return do |request|
      transition = JSON.parse(request.body).fetch("transition")
      refused(transition.to_sym) || transition_build(request.uri.path.split("/")[-2], transition)
    end
  end

  def extend_deadline(workspace, deadline)
    @extended << [ workspace["name"], Time.iso8601(deadline) ]
    workspace["latest_build"]["deadline"] = deadline
    json({ message: "Deadline updated" })
  end

  def create(name)
    @created << name
    json(add(name, job: "pending", agent: nil), status: 201)
  end

  def transition_build(id, transition)
    workspace = @workspaces.values.find { |candidate| candidate["id"] == id }
    return { status: 404, body: "{}", headers: JSON_HEADERS } unless workspace

    @deleted << workspace["name"] if transition == "delete"
    workspace["latest_build"] = new_build(transition, "running", nil)
    json(workspace["latest_build"], status: 201)
  end

  def refused(action)
    status, message = @refusals[action]
    { status: status, body: { message: message }.to_json, headers: JSON_HEADERS } if status
  end

  def json(body, status: 200)
    { status: status, body: body.to_json, headers: JSON_HEADERS }
  end
end

# The SSH calls the runner makes on a workspace (`Coder::Infrastructure::SshRunner#exec`),
# scripted by the command's text and recorded. Answers success by default. Given to the
# code under test through `SshRunner.new`.
class FakeCoderSsh
  attr_reader :calls

  def initialize
    @calls = []
    @answers = []
  end

  # `matching` is a String or a Regexp the command contains; `result` a hash, or a block
  # that raises to simulate a call that is cut off.
  def answer(matching, result = nil, &block)
    @answers << [ matching, block || ->(*) { result } ]
  end

  def exec(workspace_name:, command:, timeout: nil, stdin_data: nil, **)
    @calls << { workspace_name: workspace_name, command: command, timeout: timeout, stdin_data: stdin_data }
    _, responder = @answers.find { |matching, _| matching.is_a?(Regexp) ? command.match?(matching) : command.include?(matching) }
    responder ? responder.call(command) : { exit_code: 0, stdout: "", stderr: "", truncated: false }
  end

  def installs = calls.select { |call| call[:stdin_data] }
  def checks = calls.reject { |call| call[:stdin_data] }
end
