# frozen_string_literal: true

FactoryBot.define do
  # A live grant, as if its code had been exchanged: Aixle Work signed in with
  # both scopes from a session that proved a password.
  factory :mcp_auth_grant, class: "MCPAuthGrant" do
    user
    client_id { MCPAuth::FirstPartyClients.client_id("work") }
    client_kind { "first_party" }
    client_name { "Aixle Work" }
    redirect_uri { "http://127.0.0.1:53682/callback" }
    scope { "mcp cli" }
    proof_provider_ids { [ IdentityProvider.password.id ] }
    code_used_at { Time.current }
    expires_at { MCPAuthToken::REFRESH_TTL.from_now }

    trait :mcp_only do
      client_id { "https://claude.ai/oauth/claude-code-client-metadata" }
      client_kind { "cimd" }
      client_name { "Claude Code (claude.ai)" }
      scope { "mcp" }
    end
  end
end
