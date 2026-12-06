# frozen_string_literal: true

# The Integrations page lists a connection by its stored name, and the AWS integration is
# called "AWS (OIDC)" from the Google build on (docs/design/google-integration.md §12).
# Only the name the platform gave it is changed.
class RenameAwsIntegrationsToAwsOidc < ActiveRecord::Migration[8.1]
  def up
    execute "UPDATE integrations SET name = 'AWS (OIDC)' WHERE provider = 'aws_oidc' AND name = 'AWS'"
  end

  def down
    execute "UPDATE integrations SET name = 'AWS' WHERE provider = 'aws_oidc' AND name = 'AWS (OIDC)'"
  end
end
