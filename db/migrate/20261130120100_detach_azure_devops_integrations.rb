# frozen_string_literal: true

# An Azure DevOps connection is no longer attached to a workflow or a step: a session reaches it
# through its repositories (docs/design/azure-devops-pull-requests-on-port.md). The links the
# session-integrations backfill made are removed, so no list holds an integration its picker
# cannot show. A session's own set is left alone: it is rebuilt from the repositories on restore.
class DetachAzureDevopsIntegrations < ActiveRecord::Migration[8.1]
  def up
    removed = %w[workflow_resource_links step_resource_links].sum do |table|
      exec_delete(<<~SQL.squish)
        DELETE FROM #{table} USING integrations
          WHERE integrations.id = #{table}.integration_id AND integrations.provider = 'azure_devops'
      SQL
    end
    say "detach_azure_devops_integrations: #{removed} links removed"
  end

  def down
    # Irreversible: an Azure DevOps connection cannot be attached any more.
  end
end
