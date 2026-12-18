# frozen_string_literal: true

# GitLab hook secrets were stored as plaintext. They are encrypted here into
# their own column. The plaintext copy stays for this release: pods still on the
# previous one authenticate deliveries by it while this one rolls out. The model
# empties it on every write, and the next release drops the column.
class EncryptRepositoryWebhookSecrets < ActiveRecord::Migration[8.1]
  def up
    add_column :repositories, :encrypted_webhook_secret, :text unless column_exists?(:repositories, :encrypted_webhook_secret)
    Repository.reset_column_information

    Repository.unscoped.where.not(webhook_secret: [ nil, "" ]).find_each do |repository|
      plaintext = repository.read_attribute(:webhook_secret)
      repository.update_columns(
        encrypted_webhook_secret: repository.send(:encrypt_secret, plaintext, column: "encrypted_webhook_secret")
      )
    end
  end

  def down
    Repository.reset_column_information
    Repository.unscoped.where.not(encrypted_webhook_secret: [ nil, "" ]).find_each do |repository|
      repository.update_columns(webhook_secret: repository.webhook_secret)
    end
    remove_column :repositories, :encrypted_webhook_secret
  end
end
