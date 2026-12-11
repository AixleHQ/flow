# frozen_string_literal: true

require "test_helper"

# Runners::Core::Management.form_attributes (docs/design/agent-runtimes/runner-coder.md §7.1): the
# type and the integration are chosen once, when the runner is created.
class Runners::Core::ManagementFormTest < ActiveSupport::TestCase
  def params(**runner)
    ActionController::Parameters.new(runner: { name: "Farm", max_concurrency: 2, runner_type: "coder", integration_id: 7, **runner })
  end

  test "creating permits the type and the integration" do
    attributes = Runners::Core::Management.form_attributes(params, creating: true)

    assert_equal "coder", attributes[:runner_type]
    assert_equal 7, attributes[:integration_id]
    assert_equal "Farm", attributes[:name]
  end

  test "updating permits neither the type nor the integration" do
    attributes = Runners::Core::Management.form_attributes(params, creating: false)

    assert_not attributes.key?(:runner_type)
    assert_not attributes.key?(:integration_id)
    assert_equal 2, attributes[:max_concurrency]
  end

  test "creating without an integration leaves the key out" do
    attributes = Runners::Core::Management.form_attributes(ActionController::Parameters.new(runner: { name: "Farm", runner_type: "manual" }), creating: true)

    assert_not attributes.key?(:integration_id)
  end

  test "permitted_attributes takes a plain hash and keeps the type and the integration for a creation only" do
    given = { name: "Farm", max_concurrency: 2, runner_type: "coder", integration_id: 7, config: { "a" => 1 }, created_by_id: 1 }

    assert_equal %i[name max_concurrency runner_type integration_id config].sort,
                 Runners::Core::Management.permitted_attributes(given, creating: true).keys.sort
    assert_equal %i[name max_concurrency config].sort,
                 Runners::Core::Management.permitted_attributes(given.stringify_keys, creating: false).keys.sort
  end

  test "transition fires an event the status allows and leaves the runner alone otherwise" do
    runner = create(:runner)

    assert Runners::Core::Management.transition(runner, :disable)
    assert_equal "disabled", runner.reload.status
    assert_not Runners::Core::Management.transition(runner, :disable)
    assert_equal "disabled", runner.reload.status
  end

  test "transition serves only disable and enable" do
    runner = create(:runner)
    status = runner.status

    %i[revoke mark_degraded].each do |event|
      assert_raises(ArgumentError) { Runners::Core::Management.transition(runner, event) }
    end
    assert_equal status, runner.reload.status
  end

  test "type_catalog is plain data, and runner_types is the same catalog shaped for the page" do
    catalog = Runners::Core::Management.type_catalog
    page = Runners::Core::Management.runner_types

    assert_equal catalog.pluck(:runner_type), page.pluck(:runner_type)
    assert_equal catalog.pluck(:capabilities), page.pluck(:capabilities)
    assert_not_includes catalog.to_json, DeepKeyCamelizer::PRESERVE_MARKER
    assert_equal [ "configSchema" ], page.first[DeepKeyCamelizer::PRESERVE_MARKER]
  end
end
