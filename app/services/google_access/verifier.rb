# frozen_string_literal: true

module GoogleAccess
  # The integration page's Verify (docs/design/google-integration.md §8): get a token the
  # way a step would, with the integration's own `verify:` subject, ask tokeninfo what it
  # carries, and drop it. `userinfo.email` is added for this call only, without which
  # tokeninfo does not name the account.
  class Verifier
    EMAIL_SCOPE = "https://www.googleapis.com/auth/userinfo.email"

    Result = Data.define(:ok, :account_email, :scopes, :failure, :message, :subject, :member)

    def initialize(role:)
      @role = role
    end

    def call
      subject = OidcIssuer::Subject.for_verify(@role.integration)
      exchange = ServiceAccountExchange.new(role: @role, extra_scopes: [ EMAIL_SCOPE ])
      token = exchange.call(Token.mint(role: @role, subject: subject, claims: claims).token)
      info = exchange.client.tokeninfo(token.token)
      Result.new(ok: true, account_email: info.email, scopes: info.scopes - [ EMAIL_SCOPE ], failure: nil,
                 message: nil, subject: subject, member: member(subject))
    rescue Error => e
      Result.new(ok: false, account_email: nil, scopes: [], failure: Explanation.failure_kind(e),
                 message: Explanation.call(e, role: @role, member: member(subject)),
                 subject: subject, member: member(subject))
    end

    private

    def claims
      { flow_kind: "verify", flow_workflow: "verify", flow_project: @role.integration.project_id }
    end

    def member(subject)
      @role.principal(subject)
    end
  end
end
