# frozen_string_literal: true

require "test_helper"

# The runner protocol's conformance fixtures, runner/protocol/fixtures/v1/,
# run against the default routes, which draw /runner/v1/* since row 26a, and
# again in the gateway's mode (RunnerProtocolConformanceGatewayModeTest) until
# row 26e removes it (docs/design/agent-runtimes/DESIGN.md §6,
# §14.1; the format is runner/protocol/fixtures/README.md). Every fixture file
# is one test, so a new file is picked up without a code change, and a fixture
# the gateway does not satisfy, or one this harness cannot read, fails the
# suite. The setup steps call the real services.
#
# Timing and concurrency (the long-poll's wake-up, races) are not fixtures:
# they stay in RunnerGatewayOperationsTest and the service tests.
class RunnerProtocolConformanceTest < ActionDispatch::IntegrationTest
  FIXTURE_DIR = Rails.root.join("runner/protocol/fixtures/v1")
  DEFAULT_HEADERS = { "X-Aixle-Runner-Protocol" => "1", "X-Aixle-Runner-Version" => "1.4.0" }.freeze
  RUNNER_VERSION = "1.4.0"
  PROTOCOL_VERSION = "1"
  OP_DEADLINE = 5.minutes

  INTERPOLATION = /\{\{([a-z0-9_.]+)\}\}/
  VARIABLE_NAME = /\A[a-z0-9_.]+\z/
  # PROTOCOL.md §1: UTC, a `Z` offset, whole seconds.
  TIMESTAMP = /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z\z/
  TYPES = {
    "string" => ->(value) { value.is_a?(String) },
    "integer" => ->(value) { value.is_a?(Integer) },
    "boolean" => ->(value) { value == true || value == false },
    "object" => ->(value) { value.is_a?(Hash) },
    "array" => ->(value) { value.is_a?(Array) },
    "timestamp" => ->(value) { timestamp?(value) }
  }.freeze

  # The arguments each setup step takes, and whether it requires them.
  SETUP_STEPS = {
    "registration_token" => { "as" => true },
    "registered_machine" => { "as" => true, "name" => false },
    "session_on_machine" => { "machine" => true, "as" => true },
    "session_holds_machine" => { "machine" => true, "session" => true },
    "upstream_answers" => { "route" => true, "status" => true, "body" => false },
    "op_enqueued" => { "machine" => true, "session" => false, "as" => true, "op" => true, "payload" => true },
    "runner_revoked" => {},
    "flag_off" => {},
    "flag_on" => {},
    "tunnel_on" => {},
    "time_passes" => { "seconds" => true },
    "release_pins" => { "min_version" => false, "recommended_version" => false, "binaries" => false }
  }.freeze
  EXCHANGE_KEYS = %w[request response capture].freeze
  REQUEST_KEYS = %w[method path token headers body].freeze
  RESPONSE_KEYS = %w[status headers body].freeze
  METHODS = %w[GET POST DELETE].freeze

  # A fixture this harness cannot read: an unknown key, step or matcher, or a
  # variable used before it is defined.
  class FixtureError < StandardError; end

  def self.protocol_fixture_paths
    FIXTURE_DIR.glob("**/*.json").sort
  end

  # The `$type: timestamp` matcher (README "Matching a body"): the canonical
  # `YYYY-MM-DDTHH:MM:SSZ` of a real instant. The value is parsed and must
  # serialize back to itself, so an impossible date or time (a month 13, a
  # 30 February, a leap second), which Time either refuses or rolls over, does
  # not match.
  def self.timestamp?(value)
    return false unless value.is_a?(String) && value.match?(TIMESTAMP)

    Time.iso8601(value).utc.iso8601 == value
  rescue ArgumentError
    false
  end

  setup do
    @company = create(:company)
    @runner = create(:runner, :manual, company: @company)
    @project = create(:project, :standalone, company: @company)
    FeatureFlag.find_or_create_by!(key: "external_runners").overrides.create!(company: @company, enabled: true,
                                                                               reason: "conformance")
    @variables = {}
  end

  test "the fixtures of protocol 1 are there" do
    assert_not_empty self.class.protocol_fixture_paths, "no fixture under #{FIXTURE_DIR}"
  end

  test "the timestamp matcher takes only the canonical UTC form of a real instant" do
    assert self.class.timestamp?("2026-10-31T14:00:00Z")
    assert self.class.timestamp?("2028-02-29T23:59:59Z")

    [
      "2026-99-99T99:99:99Z", "2026-13-01T00:00:00Z", "2026-02-30T00:00:00Z", "2026-10-31T24:00:00Z",
      "2026-10-31T23:59:60Z", "2026-10-31T14:00:00.123Z", "2026-10-31T14:00:00+00:00",
      "2026-10-31T15:00:00+01:00", "2026-10-31T14:00:00", "2026-10-31 14:00:00Z", "2026-10-31T14:00Z",
      "2026-10-31t14:00:00z", "", nil, 1_793_455_200
    ].each { |value| assert_not self.class.timestamp?(value), "#{value.inspect} must not match $type: timestamp" }
  end

  protocol_fixture_paths.each do |path|
    name = path.relative_path_from(FIXTURE_DIR).to_s

    test "fixture #{name}" do
      run_fixture(name, JSON.parse(path.read))
    end
  end

  private

  def run_fixture(name, fixture)
    check_keys(fixture, %w[description steps], name)
    raise FixtureError, "#{name}: `description` must be a string" unless fixture["description"].is_a?(String)
    steps = fixture["steps"]
    raise FixtureError, "#{name}: `steps` must be a non-empty array" unless steps.is_a?(Array) && steps.any?

    steps.each.with_index(1) do |step, number|
      where = "#{name}, step #{number}"
      raise FixtureError, "#{where}: a step must be an object" unless step.is_a?(Hash)

      step.key?("given") ? given(step, where) : exchange(step, where)
    end
  end

  # == setup steps ==

  def given(step, where)
    arguments = SETUP_STEPS.fetch(step["given"]) { raise FixtureError, "#{where}: unknown setup step #{step['given'].inspect}" }
    check_keys(step, [ "given", *arguments.keys ], where)
    missing = arguments.select { |_key, required| required }.keys - step.keys
    raise FixtureError, "#{where}: #{step['given']} needs #{missing.join(', ')}" if missing.any?

    case step["given"]
    when "registration_token"
      define(step["as"], Runners::Infrastructure::Credentials::Tokens.mint_unbound_registration!(@runner), where)
    when "registered_machine"
      register_machine(step["as"], step.fetch("name", step["as"]), where)
    when "session_on_machine"
      session_on_machine(step, where)
    when "session_holds_machine"
      session_holds_machine(step, where)
    when "upstream_answers"
      upstream_answers(step, where)
    when "op_enqueued"
      enqueue_op(step, where)
    when "runner_revoked"
      Runners::Core::Registration.revoke_runner!(@runner)
    when "flag_off", "flag_on"
      flag_override.update!(enabled: step["given"] == "flag_on")
    when "tunnel_on"
      # The platform offers the interactive tunnel: a relay is configured (a ticket key) and
      # the check-in tells runners to connect (a mode), Settings.runners.relay.
      Settings.runners.relay.stubs(:ticket_key).returns("a-ticket-key-of-32-characters-xx")
      Runners::Infrastructure::Relay::TunnelTicket.stubs(:mode).returns(Runners::Infrastructure::Relay::TunnelTicket::MODES.first)
    when "time_passes"
      raise FixtureError, "#{where}: `seconds` must be a positive integer" unless step["seconds"].is_a?(Integer) && step["seconds"].positive?

      travel step["seconds"].seconds
    when "release_pins"
      pin_release(step, where)
    end
  end

  # The platform's pins for the rest of the scenario: the committed
  # `runners.release` block of config/settings.yml with the step's keys in
  # place of its own, a key the step leaves out being null (`binaries`: none).
  def pin_release(step, where)
    committed = Settings.runners.release.to_h.deep_stringify_keys
    pins = committed.merge("min_version" => step["min_version"], "recommended_version" => step["recommended_version"],
                           "binaries" => step.fetch("binaries", {}))
    Runners::Infrastructure::Gateway::Release.stubs(:pins).returns(Runners::Infrastructure::Gateway::Release.parse(pins))
  rescue Runners::Infrastructure::Gateway::Release::InvalidPins => e
    raise FixtureError, "#{where}: #{e.message}"
  end

  def register_machine(as, name, where)
    credential = Runners::Infrastructure::Credentials::Tokens.usable(Runners::Infrastructure::Credentials::Tokens.mint_unbound_registration!(@runner), kind: :registration)
    result = Runners::Core::Registration.register!(credential, name: name, os: "linux", arch: "amd64", facts: {},
                                                         auto_update: true,
                                                         runner_version: RUNNER_VERSION, protocol_version: PROTOCOL_VERSION)
    define("#{as}.access_token", result.pair.access_token, where)
    define("#{as}.refresh_token", result.pair.refresh_token, where)
    define("#{as}.environment_id", result.environment.id, where)
  end

  # A session of the runner that runs on the machine, as Runners::Machines
  # leaves it.
  def session_on_machine(step, where)
    environment = @runner.environments.find(variable("#{step['machine']}.environment_id", where))
    session = create(:terminal_session, :agent_session, user: @project.owner, project: @project, runner: @runner,
                                                        runner_environment: environment, mode: "non_interactive",
                                                        initial_prompt: "go")
    define("#{step['as']}.id", session.id, where)
    define("#{step['as']}.mcp_key", session.mcp_key, where)
  end

  # The session takes the machine, as Runners::Machines does.
  def session_holds_machine(step, where)
    environment = @runner.environments.find(variable("#{step['machine']}.environment_id", where))
    session = TerminalSession.find(variable("#{step['session']}.id", where))
    RunnerEnvironment.where(current_session_id: session.id).where.not(id: environment.id).update_all(current_session_id: nil)
    environment.update!(current_session_id: session.id)
  end

  # The platform's endpoint of a proxy route answers with this status and
  # JSON body (WebMock stands in for it).
  def upstream_answers(step, where)
    route = Runners::Infrastructure::Gateway::Proxy.route(step["route"])
    raise FixtureError, "#{where}: #{step['route'].inspect} is not a proxy route" if route.nil?
    raise FixtureError, "#{where}: `status` must be an integer" unless step["status"].is_a?(Integer)

    base = Runners::Infrastructure::Gateway::Proxy.upstream_url(route, "", nil).to_s
    stub_request(:any, /\A#{Regexp.escape(base)}/)
      .to_return(status: step["status"], body: step.key?("body") ? step["body"].to_json : "",
                 headers: { "Content-Type" => "application/json" })
  end

  # The platform enqueues an op only while its session holds the machine
  # (Runners::Infrastructure::Operations::Queue.enqueue!), so the op's session, or for an environment
  # op whichever session of the machine is at hand, is made its holder first,
  # as Runners::Machines would have.
  def enqueue_op(step, where)
    environment = @runner.environments.find(variable("#{step['machine']}.environment_id", where))
    session = if step.key?("session")
      TerminalSession.find(variable("#{step['session']}.id", where))
    else
      environment.reload.current_session || TerminalSession.where(runner_environment: environment).first ||
        create(:terminal_session, :agent_session, user: @project.owner, project: @project, runner: @runner,
                                                  runner_environment: environment, mode: "non_interactive", initial_prompt: "go")
    end
    RunnerEnvironment.where(current_session_id: session.id).where.not(id: environment.id).update_all(current_session_id: nil)
    environment.update!(current_session_id: session.id)
    operation = Runners::Infrastructure::Operations::Queue.enqueue!(environment, op: step["op"], payload: step["payload"], session: session,
                                                          deadline_at: OP_DEADLINE.from_now.change(usec: 0))
    define("#{step['as']}.id", operation.id, where)
    define("#{step['as']}.sequence", operation.sequence, where)
    define("#{step['as']}.deadline_at", operation.deadline_at.iso8601, where)
  end

  def flag_override
    FeatureFlag.find_by!(key: "external_runners").overrides.find_by!(company: @company)
  end

  # == exchanges ==

  def exchange(step, where)
    check_keys(step, EXCHANGE_KEYS, where)
    request = step["request"]
    expected = step["response"]
    raise FixtureError, "#{where}: an exchange needs `request` and `response` objects" unless request.is_a?(Hash) && expected.is_a?(Hash)

    send_request(request, where)
    assert_response_matches(expected, where)
    captures = step["capture"] || {}
    raise FixtureError, "#{where}: `capture` must be an object" unless captures.is_a?(Hash)

    body = JSON.parse(response.body) if captures.any?
    captures.each { |name, pointer| define(name, at_pointer(body, pointer, where), where) }
  end

  def send_request(request, where)
    check_keys(request, REQUEST_KEYS, where)
    method = request["method"]
    raise FixtureError, "#{where}: `method` must be one of #{METHODS.join(', ')}" unless METHODS.include?(method)
    raise FixtureError, "#{where}: `path` must be a string" unless request["path"].is_a?(String)

    headers = request_headers(request, where)
    path = interpolate(request["path"], where)
    # A String `params` is sent as the raw body, as a runner sends it.
    if request.key?("body")
      body = substitute(request["body"], where).to_json
      public_send(method.downcase, path, params: body, headers: headers.merge("Content-Type" => "application/json"))
    else
      public_send(method.downcase, path, headers: headers)
    end
  end

  def request_headers(request, where)
    headers = DEFAULT_HEADERS.dup
    headers["Authorization"] = "Bearer #{interpolate(request['token'], where)}" if request.key?("token")
    (request["headers"] || {}).each do |name, value|
      headers.delete_if { |existing, _| existing.casecmp?(name) }
      headers[name] = interpolate(value, where) unless value.nil?
    end
    headers
  end

  def assert_response_matches(expected, where)
    check_keys(expected, RESPONSE_KEYS, where)
    assert_equal expected.fetch("status"), response.status, "#{where}: the status. The body was #{response.body}"
    (expected["headers"] || {}).each do |name, value|
      if value.nil?
        assert_nil response.headers[name], "#{where}: the #{name} header must be absent"
      else
        assert_equal value, response.headers[name], "#{where}: the #{name} header"
      end
    end
    return unless expected.key?("body")

    if expected["body"].nil?
      assert_empty response.body, "#{where}: the body must be empty"
    else
      mismatches = []
      match(expected["body"], JSON.parse(response.body), "", mismatches, where)
      assert_empty mismatches, "#{where}: the body #{response.body} does not match:\n#{mismatches.join("\n")}"
    end
  end

  # Appends to `mismatches` every place where `actual` does not match
  # `expected` (README "Matching a body"). Objects must have exactly the
  # expected keys, so a changed response shape fails.
  def match(expected, actual, pointer, mismatches, where)
    if (matcher = matcher(expected, where))
      kind, argument = matcher
      matched = case kind
      when "$type" then TYPES.fetch(argument) { raise FixtureError, "#{where}: unknown $type #{argument.inspect}" }.call(actual)
      when "$prefix" then actual.is_a?(String) && actual.start_with?(argument)
      when "$var" then actual == variable(argument, where)
      end
      mismatches << "#{pointer.presence || '/'}: expected #{expected.to_json}, got #{actual.to_json}" unless matched
    elsif expected.is_a?(Hash)
      return mismatches << "#{pointer.presence || '/'}: expected an object, got #{actual.to_json}" unless actual.is_a?(Hash)

      (expected.keys - actual.keys).each { |key| mismatches << "#{pointer}/#{key}: missing" }
      (actual.keys - expected.keys).each { |key| mismatches << "#{pointer}/#{key}: not expected" }
      (expected.keys & actual.keys).each { |key| match(expected[key], actual[key], "#{pointer}/#{key}", mismatches, where) }
    elsif expected.is_a?(Array)
      unless actual.is_a?(Array) && actual.size == expected.size
        return mismatches << "#{pointer.presence || '/'}: expected #{expected.size} items, got #{actual.to_json}"
      end

      expected.zip(actual).each_with_index { |(item, value), index| match(item, value, "#{pointer}/#{index}", mismatches, where) }
    elsif expected != actual || expected.class != actual.class
      mismatches << "#{pointer.presence || '/'}: expected #{expected.to_json}, got #{actual.to_json}"
    end
  end

  # [kind, argument] for an object of one `$` key, nil for any other value.
  def matcher(value, where)
    return nil unless value.is_a?(Hash) && value.size == 1 && value.keys.first.start_with?("$")

    kind, argument = value.first
    raise FixtureError, "#{where}: unknown matcher #{kind}" unless %w[$type $prefix $var].include?(kind)

    [ kind, argument ]
  end

  # == variables ==

  # A request body with every {"$var": name} replaced by the variable's value.
  def substitute(value, where)
    if value.is_a?(Hash) && value.size == 1 && value.keys.first.start_with?("$")
      raise FixtureError, "#{where}: a request body takes only $var, not #{value.keys.first}" unless value.key?("$var")

      variable(value["$var"], where)
    elsif value.is_a?(Hash)
      value.transform_values { |item| substitute(item, where) }
    elsif value.is_a?(Array)
      value.map { |item| substitute(item, where) }
    else
      value
    end
  end

  def interpolate(string, where)
    raise FixtureError, "#{where}: expected a string, got #{string.inspect}" unless string.is_a?(String)

    string.gsub(INTERPOLATION) { variable(Regexp.last_match(1), where).to_s }
  end

  def define(name, value, where)
    raise FixtureError, "#{where}: #{name.inspect} is not a variable name" unless name.is_a?(String) && name.match?(VARIABLE_NAME)
    raise FixtureError, "#{where}: #{name} is already defined" if @variables.key?(name)

    @variables[name] = value
  end

  def variable(name, where)
    @variables.fetch(name) { raise FixtureError, "#{where}: #{name.inspect} is not defined" }
  end

  # RFC 6901.
  def at_pointer(document, pointer, where)
    raise FixtureError, "#{where}: #{pointer.inspect} is not a JSON Pointer" unless pointer.is_a?(String) && pointer.start_with?("/")

    pointer.split("/", -1).drop(1).reduce(document) do |node, token|
      token = token.gsub("~1", "/").gsub("~0", "~")
      if node.is_a?(Hash) && node.key?(token)
        node[token]
      elsif node.is_a?(Array) && token.match?(/\A(?:0|[1-9]\d*)\z/) && token.to_i < node.size
        node[token.to_i]
      else
        raise FixtureError, "#{where}: the response has nothing at #{pointer}"
      end
    end
  end

  def check_keys(object, allowed, where)
    unknown = object.keys - allowed
    raise FixtureError, "#{where}: unknown key #{unknown.join(', ')}" if unknown.any?
  end
end

# The same fixtures against the routes of the gateway's own process.
class RunnerProtocolConformanceGatewayModeTest < RunnerProtocolConformanceTest
  include ProcessModeHelper::RunnerGateway
end
