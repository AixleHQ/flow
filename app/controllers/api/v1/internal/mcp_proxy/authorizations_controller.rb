# frozen_string_literal: true

module Api
  module V1
    module Internal
      module MCPProxy
        # The MCP proxy's question before every request it forwards
        # (docs/design/mcp-step-tool-allowlist.md §4.2): may this session key reach
        # this server, where is the server, which headers carry its credential, and
        # which tools does the session's limit allow. The proxy holds the answer for
        # one request only, so a session that ends or a credential that is revoked
        # stops at the next request.
        #
        # Authenticated by `Settings.mcp.proxy_internal_token` as
        # `Authorization: Bearer`; an app with no token set refuses every call. A
        # refusal's `message` reaches the agent as the JSON-RPC error.
        class AuthorizationsController < Api::V1::Internal::ApplicationController
          REMOTE_TRANSPORTS = %w[http sse].freeze

          before_action :authenticate_proxy!

          def create
            session = authenticated_session
            return refuse(:unauthorized, "Unauthorized: valid session key required") if session.nil?

            server = session.mcp_servers.unarchived.find_by(id: params[:server_id].to_s, enabled: true)
            return refuse(:not_found, "This session has no such MCP server") if server.nil? || !remote?(server)
            return refuse(:bad_gateway, "The MCP server could not be reached") if unsafe?(server)

            allowed = ::MCP::ToolLimit.for(session, server)
            return refuse(:forbidden, off_http_message(server)) if allowed && !::MCP::ToolLimit.limitable?(server)

            response.set_header("Cache-Control", "no-store")
            render json: {
              upstream: server.url,
              transport: server.transport.to_s,
              headers: ::MCP::ServerCredentials.new(session).headers(server),
              limited: !allowed.nil?,
              allowed_tools: allowed,
              server_name: server.name,
              session_id: session.id,
              server_id: server.id
            }
          rescue Oauth::ReauthRequired
            refuse(:bad_gateway, "The connection to this MCP server has expired; a person has to connect it again")
          end

          private

          def authenticate_proxy!
            expected = Settings.mcp.proxy_internal_token.to_s
            given = request.authorization.to_s[/\ABearer (\S+)\z/, 1].to_s
            valid = expected.present? && given.present? &&
                    ActiveSupport::SecurityUtils.secure_compare(Digest::SHA256.hexdigest(given), Digest::SHA256.hexdigest(expected))
            head :unauthorized unless valid
          end

          def authenticated_session
            key = params[:session_key].to_s
            return nil if key.blank?

            session = ::MCP::SessionKey.lookup(key)
            session if session&.active? && session.owner_entitled?
          end

          def remote?(server) = REMOTE_TRANSPORTS.include?(server.transport.to_s) && server.url.present?

          # A limit set while the server was on http outlives a change of its transport. On
          # the legacy SSE transport the agent sees the server's message path and session id,
          # which many such servers accept without the credential, so the limit cannot hold.
          def off_http_message(server)
            "#{server.name} has a tool limit, which needs the http transport, and now uses #{server.transport}; " \
              "a person removes the limit or moves the server back to http"
          end

          # Checked again on every request: the URL was checked when it was saved, but
          # what its name resolves to can change since. The proxy checks the address it
          # dials as well.
          def unsafe?(server)
            UrlSafetyValidator.errors_for(server.url, require_https: server.auth_type_oauth?).any?
          end

          def refuse(status, message)
            response.set_header("Cache-Control", "no-store")
            render json: { message: message }, status: status
          end
        end
      end
    end
  end
end
