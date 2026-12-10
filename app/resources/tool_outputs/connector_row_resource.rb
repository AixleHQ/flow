# frozen_string_literal: true

module ToolOutputs
  # One result of search_connector_catalog: a catalog entry, not an install.
  class ConnectorRowResource < BaseResource
    typelize_from Connector

    attributes :name

    typelize :string
    attribute(:title, &:picker_name)

    typelize "string | null"
    attribute(:description) { |connector| connector.description&.truncate(200) }

    attributes :version

    attribute(:status) { |connector| connector.status.to_s }

    # The registry verified this publisher owns the domain, rather than merely holding a
    # GitHub account: the one provenance signal the catalog has.
    typelize :boolean
    attribute(:vendor_published, &:vendor_published?)

    typelize :boolean
    attribute(:installable, &:installable?)
  end
end
