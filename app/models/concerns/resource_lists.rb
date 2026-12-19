# frozen_string_literal: true

# A record's resource id lists (`tool_ids`, `base_repository_ids`, …), kept as
# its resource links. Each list is a virtual attribute that stays nil until it
# is assigned: an assigned list reads as assigned until the record saves and
# then replaces the links; any other list reads the links, which a deleted
# resource has already dropped out of.
#
# `mcp_tool_limits` (`base_mcp_tool_limits` on a workflow) works the same way for
# the tool limits on the MCP server links, by server id: an assigned map replaces
# them all, and saving a server list alone keeps the limit of every server that
# stays listed (docs/design/mcp-step-tool-allowlist.md §4.1).
module ResourceLists
  extend ActiveSupport::Concern

  included do
    class_attribute :resource_list_columns, instance_writer: false, default: {}.freeze
    class_attribute :resource_links_name, instance_writer: false
    class_attribute :tool_limits_attribute, instance_writer: false
    validate :tool_limits_valid
    after_save :link_resource_lists
  end

  class_methods do
    def resource_lists(links, prefix: nil)
      self.resource_links_name = links
      self.resource_list_columns = ResourceLink::COLUMNS.to_h { |list, column| [ "#{prefix}#{list}", column ] }.freeze
      resource_list_columns.each_key do |list|
        attribute list, :json
        define_method(list) { will_save_change_to_attribute?(list) ? super() : linked_ids(list) }
      end

      self.tool_limits_attribute = "#{prefix}mcp_tool_limits"
      attribute tool_limits_attribute, :json
      define_method(tool_limits_attribute) do
        will_save_change_to_attribute?(tool_limits_attribute) ? assigned_tool_limits : linked_tool_limits
      end
    end
  end

  private

  # An assigned list its links do not already hold: what saving changes, and
  # what an ownership validation has to look at.
  def resource_list_changed?(list)
    will_save_change_to_attribute?(list) && ResourceLink.ids(self[list]) != linked_ids(list)
  end

  def linked_ids(list)
    return [] if new_record?

    links = public_send(resource_links_name)
    access = ResourceLink.page_access_for(list)
    links = links.select { |link| link.page_access == access } if access
    links.filter_map(&resource_list_columns.fetch(list.to_s))
  end

  def link_resource_lists
    assigned = resource_list_columns.select { |list, _| saved_change_to_attribute?(list) }
    limits_assigned = saved_change_to_attribute?(tool_limits_attribute)
    return if assigned.empty? && !limits_assigned

    links = association(resource_links_name)
    pages, others = assigned.partition { |list, _| ResourceLink.page_access_for(list) }
    others.each { |list, column| links.klass.replace!(self, column, self[list]) }
    link_page_lists(links.klass) if pages.any?
    links.klass.replace_tool_limits!(self, assigned_tool_limits) if limits_assigned
    links.reset
  end

  # The limits on the server links, by server id; a server without one is absent.
  def linked_tool_limits
    return {} if new_record?

    public_send(resource_links_name).each_with_object({}) do |link, limits|
      limits[link.mcp_server_id] = link.mcp_allowed_tools if link.mcp_server_id && !link.mcp_allowed_tools.nil?
    end
  end

  def assigned_tool_limits
    MCP::ToolLimit.normalize_map(self[tool_limits_attribute]).compact
  rescue MCP::ToolLimit::Invalid
    {}
  end

  # A limit has to name a server on the list it limits.
  def tool_limits_valid
    return unless will_save_change_to_attribute?(tool_limits_attribute)

    limits = MCP::ToolLimit.normalize_map(self[tool_limits_attribute])
    listed = ResourceLink.ids(public_send(tool_limits_attribute.sub("mcp_tool_limits", "mcp_server_ids")))
    stray = limits.keys - listed
    errors.add(tool_limits_attribute, "names MCP server #{stray.join(', ')}, which is not on the list") if stray.any?
  rescue MCP::ToolLimit::Invalid => e
    errors.add(tool_limits_attribute, e.message)
  end

  def link_page_lists(klass)
    by_access = resource_list_columns.keys.select { |list| ResourceLink.page_access_for(list) }.to_h do |list|
      [ ResourceLink.page_access_for(list).to_sym, saved_change_to_attribute?(list) ? self[list] : linked_ids(list) ]
    end
    klass.replace_pages!(self, **by_access)
  end
end
