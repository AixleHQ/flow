# frozen_string_literal: true

# Id lists on a step or a workflow's config decide what a session is handed at
# launch — SessionConfigResolver loads them by raw id, so a foreign id would
# mount another tenant's MCP server (with its headers), repository or asset.
# The write is the only place ownership can be checked.
#
# Ownership, not availability: a tool whose integration is disconnected later
# is still this project's tool. Only ids being added are checked, so a record
# that already holds a stale id stays editable.
module ProjectOwnedReferences
  OWNERS = {
    agents: ->(project) { Agent.for_project(project) },
    tools: ->(project) { Tool.where(source: "code").or(Tool.where(scope_type: "Project", scope_id: project.id)) },
    skills: ->(project) { Skill.for_project(project) },
    mcp_servers: ->(project) { MCPServer.internal_servers.or(MCPServer.where(scope_type: "Project", scope_id: project.id)) },
    assets: ->(project) {
      Asset.where(scope_type: "Project", scope_id: project.id)
           .or(Asset.where(scope_type: "Company", scope_id: project.company_id))
    },
    repositories: ->(project) { Repository.for_project(project) },
    config_items: ->(project) { ConfigItem.for_project(project) },
    aws_oidc_roles: ->(project) { AwsOidcRole.for_project(project) },
    google_roles: ->(project) { GoogleRole.for_project(project) },
    azure_roles: ->(project) { AzureRole.for_project(project) },
    integrations: ->(project) { TenantScope.owned(Integration, project: project) },
    trackers: ->(project) { TenantScope.owned(ProjectTracker, project: project).attached },
    pages: ->(project) { Page.where(project_id: project.id) }
  }.freeze

  # Lists that are access to an external account: an unknown id is refused, never dropped.
  STRICT_KINDS = %i[integrations trackers].freeze

  # `lenient:` passes an id whose row is gone, as TenantScope.foreign_existing_ids
  # does: a resource list links only ids with a row, so such an id is dropped
  # from it rather than refused.
  def self.foreign_ids(project, kind, ids, lenient: false)
    ids = Array(ids).compact_blank.map(&:to_i).uniq
    return [] if ids.empty?
    return ids if project.nil?

    owners = OWNERS.fetch(kind).call(project)
    ids = owners.klass.unscoped.where(id: ids).pluck(:id) if lenient
    ids - owners.where(id: ids).pluck(:id)
  end

  # Integrations a list may hold: the providers whose tools take an integration directly
  # (Integration::ATTACHABLE_PROVIDERS). GitHub, GitLab and Bitbucket arrive through
  # repositories and trackers through ProjectTracker, so attaching them would be a second switch.
  def self.unattachable_integration_ids(ids)
    ids = Array(ids).compact_blank.map(&:to_i).uniq
    return [] if ids.empty?

    Integration.where(id: ids).where.not(provider: Integration::ATTACHABLE_PROVIDERS).pluck(:id)
  end

  private

  def validate_attachable_integrations(attribute, before, after, label: nil)
    added = Array(after).compact_blank.map(&:to_i) - Array(before).compact_blank.map(&:to_i)
    refused = ProjectOwnedReferences.unattachable_integration_ids(added)
    return if refused.empty?

    errors.add(attribute, [ label, "contains integrations of a provider that cannot be attached: #{refused.sort.join(', ')}" ].compact.join(" "))
  end

  def validate_owned_ids(project, kind, attribute, before, after, label: nil, lenient: false)
    added = Array(after).compact_blank.map(&:to_i) - Array(before).compact_blank.map(&:to_i)
    foreign = ProjectOwnedReferences.foreign_ids(project, kind, added, lenient: lenient)
    return if foreign.empty?

    errors.add(attribute, [ label, "contains ids outside this project: #{foreign.sort.join(', ')}" ].compact.join(" "))
  end
end
