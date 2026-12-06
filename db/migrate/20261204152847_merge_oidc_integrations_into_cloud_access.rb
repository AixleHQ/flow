# frozen_string_literal: true

# AWS (OIDC) and Google Workspace & Cloud become one integration per project, Cloud access
# (docs/design/cloud-access-integration.md). An AWS row keeps its id and issuer key, so the
# trust policies customers wrote against its issuer keep working. A Google row of a project
# that also has AWS hands its roles to the AWS row and goes away: its issuer stops answering,
# so its Google Cloud provider must be pointed at the remaining issuer.
class MergeOidcIntegrationsIntoCloudAccess < ActiveRecord::Migration[8.1]
  NAME = "Cloud access (OIDC)"

  def up
    execute <<~SQL.squish
      UPDATE google_roles SET integration_id = aws.id
      FROM integrations google
      JOIN integrations aws ON aws.project_id = google.project_id AND aws.provider = 'aws_oidc'
      WHERE google.provider = 'google' AND google_roles.integration_id = google.id
    SQL
    execute <<~SQL.squish
      DELETE FROM integrations google
      USING integrations aws
      WHERE google.provider = 'google' AND aws.provider = 'aws_oidc' AND aws.project_id = google.project_id
    SQL
    execute <<~SQL.squish
      UPDATE integrations SET provider = 'cloud_access', name = #{connection.quote(NAME)}
      WHERE provider IN ('aws_oidc', 'google')
    SQL
  end

  def down
    execute <<~SQL.squish
      UPDATE integrations SET provider = 'aws_oidc', name = 'AWS (OIDC)' WHERE provider = 'cloud_access'
    SQL
  end
end
