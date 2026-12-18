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
    tracker_ids: :project_tracker_id, page_ids: :page_id, edit_page_ids: :page_id
  }.freeze

  # The two page lists share `page_id`; `page_access` tells a page given to read
  # from one given to edit (docs/design/interactive-pages.md §6.5).
  PAGE_ACCESS = { "page_ids" => "read", "edit_page_ids" => "edit" }.freeze

  def self.ids(list) = Array(list).compact_blank.map(&:to_i).select(&:positive?).uniq

  def self.page_access_for(list) = PAGE_ACCESS[list.to_s.delete_prefix("base_")]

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
    belongs_to :page, optional: true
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
        keep_tool_limits!(owner, rows) if column == :mcp_server_id
        where(owner_column => owner.id).where.not(column => nil).delete_all
        insert_all!(rows) if rows.any?
      end
    end

    # Sets the tool limits of the owner's MCP server links; a server it does not
    # name gets no limit.
    def replace_tool_limits!(owner, limits)
      transaction do
        where(owner_column => owner.id).where.not(mcp_server_id: nil).update_all(mcp_allowed_tools: nil)
        limits.each do |server_id, tools|
          next if tools.nil?

          where(owner_column => owner.id, mcp_server_id: server_id).update_all(mcp_allowed_tools: tools)
        end
      end
    end

    # The tool limits of the owner's MCP server links, by server id.
    def tool_limits(owner)
      where(owner_column => owner.id).where.not(mcp_server_id: nil).where.not(mcp_allowed_tools: nil)
        .pluck(:mcp_server_id, :mcp_allowed_tools).to_h
    end

    # Both page lists at once: a page moved from one to the other would otherwise
    # meet itself in the unique index. A page in both is given to edit.
    def replace_pages!(owner, read:, edit:)
      edit = ResourceLink.ids(edit)
      read = ResourceLink.ids(read) - edit
      present = Page.where(id: read + edit).pluck(:id).to_set
      rows = [ [ edit, "edit" ], [ read, "read" ] ].flat_map do |ids, access|
        ids.select { |id| present.include?(id) }.map { |id| { owner_column => owner.id, page_id: id, page_access: access } }
      end
      rows = rows.each_with_index.map { |row, position| row.merge(position: position) }

      transaction do
        where(owner_column => owner.id).where.not(page_id: nil).delete_all
        insert_all!(rows) if rows.any?
      end
    end

    private

    # A server that stays on the list keeps its limit: dropping it would open every tool.
    def keep_tool_limits!(owner, rows)
      limits = tool_limits(owner)
      rows.each { |row| row[:mcp_allowed_tools] = limits[row[:mcp_server_id]] }
    end
  end
end
