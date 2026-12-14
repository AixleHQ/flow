# frozen_string_literal: true

module MCPAuth
  # Aixle's own apps: Aixle Work on the desktop and the terminal CLI. Each is a
  # client ID metadata document served by this Aixle (/mcp-oauth/clients/<key>) and
  # known from this list, so it is resolved without a request to anywhere: a
  # self-hosted Aixle with no way out to the internet signs them in too.
  #
  # Only these may ask for the `cli` scope (docs/design/client-api.md).
  module FirstPartyClients
    # A native app listens on a loopback port it picks at run time (RFC 8252 §7.3);
    # RedirectUri matches a loopback URI on any port.
    LOOPBACK_REDIRECT_URIS = %w[http://127.0.0.1/callback http://localhost/callback].freeze

    CLIENTS = {
      "work" => { name: "Aixle Work", redirect_uris: LOOPBACK_REDIRECT_URIS },
      "cli" => { name: "Aixle CLI", redirect_uris: LOOPBACK_REDIRECT_URIS }
    }.freeze

    module_function

    def client_id(key) = "#{Endpoints.issuer}/mcp-oauth/clients/#{key}"

    def key_for(value)
      CLIENTS.each_key.find { |key| client_id(key) == value.to_s }
    end

    def resolve(value)
      key = key_for(value)
      return nil if key.nil?

      Client.new(client_id: client_id(key), kind: "first_party", name: CLIENTS[key][:name],
                 host: URI(Endpoints.issuer).host, redirect_uris: CLIENTS[key][:redirect_uris])
    end

    # The registration a client ID metadata document carries (draft-ietf-oauth-client-id-metadata-document).
    def document(key)
      client = CLIENTS.fetch(key)
      {
        client_id: client_id(key),
        client_name: client[:name],
        redirect_uris: client[:redirect_uris],
        grant_types: %w[authorization_code refresh_token],
        response_types: [ "code" ],
        token_endpoint_auth_method: "none",
        scope: Endpoints::SCOPES.join(" ")
      }
    end
  end
end
