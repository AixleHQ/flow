# frozen_string_literal: true

# One entry of a step's or a workflow's resource list. Exactly one resource
# column is set, and its foreign key drops the entry when the resource is deleted.
# The lists themselves are read and written through ResourceLists.
module ResourceLink
  extend ActiveSupport::Concern

  COLUMNS = {
    tool_ids: :tool_id, skill_ids: :skill_id, mcp_server_ids: :mcp_server_id,
    asset_ids: :asset_id, repository_ids: :repository_id, config_item_ids: :config_item_id,
    aws_oidc_role_ids: :aws_oidc_role_id, google_role_ids: :google_role_id, azure_role_ids: :azure_role_id,
    integration_ids: :integration_id,
    tracker_ids: :project_tracker_id
  }.freeze

  def self.ids(list) = Array(list).compact_blank.map(&:to_i).select(&:positive?).uniq

  included do
    belongs_to :tool, optional: true
    belongs_to :skill, optional: true
    belongs_to :mcp_server, class_name: "MCPServer", optional: true
    belongs_to :asset, optional: true
    belongs_to :repository, optional: true
    belongs_to :config_item, optional: true
    belongs_to :aws_oidc_role, optional: true
    belongs_to :google_role, optional: true
    belongs_to :azure_role, optional: true
    belongs_to :integration, optional: true
    belongs_to :project_tracker, optional: true
  end

  class_methods do
    # Makes the owner's links in `column` the given ids, in their order. An id
    # whose row is gone has nothing to link to and is skipped.
    def replace!(owner, column, ids)
      ids = ResourceLink.ids(ids)
      target = reflect_on_association(column.to_s.delete_suffix("_id")).klass
      present = target.where(id: ids).pluck(:id).to_set
      rows = ids.select { |id| present.include?(id) }
                .each_with_index.map { |id, position| { owner_column => owner.id, column => id, position: position } }

      transaction do
        where(owner_column => owner.id).where.not(column => nil).delete_all
        insert_all!(rows) if rows.any?
      end
    end
  end
end
