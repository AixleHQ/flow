# frozen_string_literal: true

require "test_helper"
require Rails.root.join("db/migrate/20261208045703_backfill_kiro_session_models")

class BackfillKiroSessionModelsTest < ActiveSupport::TestCase
  setup do
    @user = create(:user, :with_company)
  end

  def migrate
    BackfillKiroSessionModels.new.tap { |m| m.suppress_messages { m.up } }
  end

  def kiro_stat(models: [], events: [], source: "kiro_credits")
    UsageStatistic.create!(terminal_session: create(:terminal_session, user: @user, agent_type: "kiro_cli"),
                           source: source, models: models, events_data: events)
  end

  test "a Kiro session with no model takes the one its priced calls named, without the auxiliary one" do
    stat = kiro_stat(events: [ { "model" => "simple-task" }, { "model" => "auto" }, { "model" => "auto" } ])

    migrate

    assert_equal [ "auto" ], stat.reload.models
  end

  test "a session that has a model, or whose calls named none, is left as it is" do
    pinned = kiro_stat(models: [ "claude-sonnet-5.5" ], events: [ { "model" => "auto" } ])
    unnamed = kiro_stat(events: [ { "creditsUsed" => 1.2 } ])
    auxiliary_only = kiro_stat(events: [ { "model" => "simple-task" } ])
    other_runtime = kiro_stat(source: "otel", events: [ { "model" => "auto" } ])

    migrate

    assert_equal [ "claude-sonnet-5.5" ], pinned.reload.models
    assert_empty unnamed.reload.models
    assert_empty auxiliary_only.reload.models
    assert_empty other_runtime.reload.models
  end
end
