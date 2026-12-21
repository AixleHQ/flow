# frozen_string_literal: true

require "test_helper"
require Rails.root.join("db/migrate/20261221113434_drop_plaintext_secret_columns")

class DropPlaintextSecretColumnsTest < ActiveSupport::TestCase
  MODELS = [ Repository, MCPServer, TerminalSession ].freeze

  setup do
    @project = create(:project, :standalone)
    migrate(:down)
  end

  teardown { MODELS.each(&:reset_column_information) }

  test "plaintext a pod of the older release left is encrypted over the stored copy before its column goes" do
    repository = create(:repository, full_name: "group/app", scope: @project, webhook_secret: "older-secret")
    repository.update_columns(webhook_secret: "written-by-an-old-pod")
    server = create(:mcp_server, scope: @project, headers: { "Authorization" => "Bearer older" })
    server.update_columns(headers: { "Authorization" => "Bearer written-by-an-old-pod" }, env: { "PORT" => 8080, "GONE" => nil })

    migrate(:up)

    assert_equal "written-by-an-old-pod", Repository.find(repository.id).webhook_secret
    server = MCPServer.find(server.id)
    assert_equal({ "Authorization" => "Bearer written-by-an-old-pod" }, server.headers)
    assert_equal({ "PORT" => "8080" }, server.env)
  end

  test "secrets that are already encrypted only are left as they are" do
    repository = create(:repository, full_name: "group/app", scope: @project, webhook_secret: "hook-secret")
    server = create(:mcp_server, scope: @project, headers: { "Authorization" => "Bearer kept" })
    bare = create(:repository, full_name: "group/bare", scope: @project)

    assert_no_changes -> { [ repository.reload.encrypted_webhook_secret, server.reload.encrypted_headers ] } do
      migrate(:up)
    end
    assert_nil Repository.find(bare.id).encrypted_webhook_secret
    assert_nil MCPServer.find(server.id).encrypted_env
  end

  test "the plaintext columns and their indexes are gone" do
    migrate(:up)

    connection = ActiveRecord::Base.connection
    assert_not connection.column_exists?(:repositories, :webhook_secret)
    assert_not connection.column_exists?(:mcp_servers, :headers)
    assert_not connection.column_exists?(:mcp_servers, :env)
    assert_not connection.column_exists?(:terminal_sessions, :mcp_key)
    assert_not connection.index_name_exists?(:repositories, "index_repositories_on_webhook_secret")
    assert_not connection.index_name_exists?(:terminal_sessions, "index_terminal_sessions_on_mcp_key")
  end

  private

  def migrate(direction)
    migration = DropPlaintextSecretColumns.new
    migration.suppress_messages { migration.migrate(direction) }
  end
end
