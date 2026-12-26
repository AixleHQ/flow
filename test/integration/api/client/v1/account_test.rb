# frozen_string_literal: true

require "test_helper"

# Who the app signed in as, and the companies and projects its sign-in reaches.
# A grant reaches a company only when the session that consented proved a
# sign-in method that company accepts.
class Api::Client::V1::AccountTest < ActionDispatch::IntegrationTest
  setup do
    @open_company = create(:company, name: "Acme")
    @sso_company = create(:company, name: "Globex")
    @user = create(:user, company: @open_company, name: "Ada Lovelace")
    create(:company_membership, user: @user, company: @sso_company, role: "admin")
    sso = create(:identity_provider, company: @sso_company, kind: "oidc", name: "Globex SSO")
    CompanyAuthPolicy.where(company: @sso_company).update_all(enabled: false)
    create(:company_auth_policy, company: @sso_company, identity_provider: sso, enabled: true)
  end

  def token_for(grant) = MCPAuthToken.issue!(grant, "access")

  def call(path, token)
    get path, headers: { "Authorization" => "Bearer #{token}" }
    response.parsed_body
  end

  test "a request without a live access token is told to sign in again" do
    get api_client_v1_me_path
    assert_response :unauthorized
    assert_equal "invalid_token", response.parsed_body["code"]
    assert_match(/error="invalid_token"/, response.headers["WWW-Authenticate"])

    grant = create(:mcp_auth_grant, user: @user)
    token = token_for(grant)
    grant.revoke!
    call(api_client_v1_me_path, token)
    assert_response :unauthorized

    expired = token_for(create(:mcp_auth_grant, user: @user))
    travel MCPAuthToken::ACCESS_TTL + 1.minute do
      call(api_client_v1_me_path, expired)
    end
    assert_response :unauthorized
  end

  test "an app connected only to the MCP server cannot use this API" do
    body = call(api_client_v1_me_path, token_for(create(:mcp_auth_grant, :mcp_only, user: @user)))

    assert_response :forbidden
    assert_equal "insufficient_scope", body["code"]
    assert_match(/scope="cli"/, response.headers["WWW-Authenticate"])
  end

  test "me names the person the app is signed in as" do
    body = call(api_client_v1_me_path, token_for(create(:mcp_auth_grant, user: @user)))

    assert_response :ok
    assert_equal({ "id" => @user.id, "name" => "Ada Lovelace", "email" => @user.email }, body["data"])
  end

  test "companies lists the ones the sign-in reaches and names the ones it leaves out" do
    body = call(api_client_v1_companies_path, token_for(create(:mcp_auth_grant, user: @user)))

    assert_response :ok
    assert_equal [ { "id" => @open_company.id, "slug" => @open_company.slug, "name" => "Acme", "role" => "employee" } ],
                 body["data"]
    assert_equal [ { "id" => @sso_company.id, "slug" => @sso_company.slug, "name" => "Globex",
                     "reason" => "sign_in_method" } ],
                 body.dig("meta", "unreachable")
  end

  test "a sign-in that reaches none of the person's companies is refused, not shown an empty account" do
    @user.company_memberships.find_by!(company: @open_company).destroy!
    token = token_for(create(:mcp_auth_grant, user: @user))

    body = call(api_client_v1_companies_path, token)
    assert_response :forbidden
    assert_equal "no_company_reach", body["code"]
    assert_equal [ "Globex" ], body.dig("details", "unreachable").pluck("name")
    assert_equal "no_company_reach", call(api_client_v1_notifications_path, token)["code"]
    assert_response :forbidden

    call(api_client_v1_me_path, token)
    assert_response :ok
  end

  test "an error is a code, a message and, when it carries data, details" do
    @user.company_memberships.find_by!(company: @open_company).destroy!

    assert_equal %w[code details message],
                 call(api_client_v1_companies_path, token_for(create(:mcp_auth_grant, user: @user))).keys.sort
    assert_equal %w[code message], call(api_client_v1_me_path, "unknown").keys.sort
  end

  test "an account in no company yet gets empty lists" do
    loner = create(:user)
    body = call(api_client_v1_companies_path, token_for(create(:mcp_auth_grant, user: loner)))

    assert_response :ok
    assert_empty body["data"]
  end

  test "projects lists what the person can open in a company the sign-in reaches" do
    mine = create(:project, company: @open_company, owner: @user, name: "Website")
    create(:project, :archived, company: @open_company, owner: @user, name: "Old site")
    create(:project, company: @open_company, owner: create(:user, company: @open_company), name: "Someone's",
                     visibility: "private")
    create(:project, company: @sso_company, owner: @user, name: "Globex work")
    token = token_for(create(:mcp_auth_grant, user: @user))

    body = call(api_client_v1_company_projects_path(@open_company), token)

    assert_response :ok
    assert_equal [ mine.id ], body["data"].pluck("id")
    assert_equal({ "slug" => mine.slug, "name" => "Website", "state" => "active" },
                 body["data"].first.slice("slug", "name", "state"))
    assert_match %r{/company/#{@open_company.slug}/projects/#{mine.id}\z}, body["data"].first["url"]

    call(api_client_v1_company_projects_path(@sso_company), token)
    assert_response :not_found
  end
end
