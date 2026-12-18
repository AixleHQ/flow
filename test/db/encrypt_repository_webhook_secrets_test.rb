# frozen_string_literal: true

require "test_helper"
require Rails.root.join("db/migrate/20261218095503_encrypt_repository_webhook_secrets")

class EncryptRepositoryWebhookSecretsTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
  end

  def migrate
    EncryptRepositoryWebhookSecrets.new.tap { |m| m.suppress_messages { m.up } }
  end

  def repository(full_name, plaintext: nil)
    create(:repository, full_name: full_name, scope: @project).tap do |repository|
      repository.update_columns(webhook_secret: plaintext) if plaintext
    end
  end

  test "a plaintext secret is encrypted, and its plaintext copy stays for pods of the previous release" do
    repository = repository("group/app", plaintext: "plain-secret")

    migrate

    repository.reload
    assert_equal "plain-secret", repository[:webhook_secret]
    assert_not_includes repository.encrypted_webhook_secret, "plain-secret"
    repository.update_columns(webhook_secret: nil)
    assert_equal "plain-secret", repository.reload.webhook_secret
  end

  test "a plaintext secret written after the first encryption replaces the encrypted one" do
    repository = repository("group/app")
    repository.update!(webhook_secret: "first-secret")
    repository.update_columns(webhook_secret: "newer-secret")

    migrate

    repository.update_columns(webhook_secret: nil)
    assert_equal "newer-secret", repository.reload.webhook_secret
  end

  test "a repository without a secret gets none" do
    repository = repository("group/app")

    migrate

    assert_nil repository.reload.encrypted_webhook_secret
  end
end
