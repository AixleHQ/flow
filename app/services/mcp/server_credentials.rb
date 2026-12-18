# frozen_string_literal: true

module MCP
  # The headers a session presents to one of its MCP servers: the stored headers
  # with their `config_item:NAME` references resolved against the items attached
  # to the session, and for an OAuth server a bearer token for the right identity
  # (per_user: the session's user; shared: the server's scope owner).
  #
  # The MCP proxy gets them for each request it forwards
  # (Api::V1::Internal::MCPProxy::AuthorizationsController), so they never enter
  # the container. Where no proxy is deployed, SessionContextService writes them
  # into the container instead.
  class ServerCredentials
    def initialize(session)
      @session = session
    end

    # @param delivered [Set, nil] collects the config items whose values were used
    # @raise [Oauth::ReauthRequired] when an OAuth server has no usable token
    def headers(server, delivered: nil)
      resolved = (server.headers || {}).transform_values { |value| resolve_references(value, delivered) }
      add_oauth_token!(server, resolved)
      resolved
    end

    private

    attr_reader :session

    def add_oauth_token!(server, headers)
      return unless server.auth_type_oauth?
      return if headers.key?("Authorization") || headers.key?("authorization")

      token = Oauth::TokenService.access_token_for(server: server, user: session.user)
      headers["Authorization"] = "Bearer #{token}" if token.present?
    end

    def resolve_references(value, delivered)
      return value unless value.is_a?(String) && value.include?("config_item:")

      value.gsub(MCPServer::CONFIG_ITEM_REFERENCE) do
        item = config_items[::Regexp.last_match(1)]
        resolved = item && item_value(item)
        next "config_item:#{::Regexp.last_match(1)}" unless resolved

        delivered&.add(item)
        resolved
      end
    end

    def config_items
      @config_items ||= begin
        ids = session.project.present? ? SessionConfigResolver.new(session).resolve_config_item_ids : []
        if ids.blank?
          {}
        else
          TenantScope.owned(ConfigItem, project: session.project, company: SessionCompany.company_for(session))
                     .where(id: ids).index_by(&:name)
        end
      end
    end

    def item_value(item)
      item.decrypted_value
    rescue Encryptable::DecryptionError
      nil
    end
  end
end
