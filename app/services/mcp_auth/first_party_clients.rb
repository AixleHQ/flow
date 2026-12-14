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

    # Letters that look like the ones of "Aixle" in a consent screen's font: other
    # scripts' lookalikes, and i, l, 1 and | that sans-serif fonts draw alike.
    LOOKALIKES = { "а" => "a", "α" => "a", "е" => "e", "ε" => "e", "ё" => "e", "х" => "x", "χ" => "x",
                   "×" => "x", "l" => "i", "1" => "i", "|" => "i", "!" => "i", "ı" => "i", "і" => "i",
                   "ι" => "i", "ӏ" => "i", "ł" => "i" }.freeze

    module_function

    # Whether a name another app gave itself reads as one of Aixle's: anything
    # that starts with "Aixle", however spelled or spaced. Only these apps may
    # carry it, so a consent screen that names Aixle is one of them.
    def name_taken?(name)
      skeleton(name).start_with?(skeleton("Aixle"))
    end

    def skeleton(name)
      name.to_s.unicode_normalize(:nfkc).downcase.gsub(/./) { |char| LOOKALIKES.fetch(char, char) }
          .gsub(/[^a-z0-9]/, "")
    end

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
