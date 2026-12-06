# frozen_string_literal: true

require "test_helper"

module GoogleAccess
  # Pins FakeGoogleStsClient to the real client's surface, and the real client to Google's
  # wire format through WebMock (docs/testing.md R4). Bodies are the shapes and messages
  # the spike saw (docs/design/google-integration.md §9, §13). No test here reaches Google.
  class StsClientContractTest < ActiveSupport::TestCase
    PROVIDER = "projects/123456789/locations/global/workloadIdentityPools/flow-p7/providers/flow"
    ACCOUNT = "reports-agent@acme-flow.iam.gserviceaccount.com"
    IAM_URL = "https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/#{ACCOUNT.sub('@', '%40')}:generateAccessToken"
    SEAM_METHODS = %i[federated_token service_account_token tokeninfo].freeze

    test "the fake implements every public method of the real client with the same parameters" do
      assert_equal SEAM_METHODS.sort, StsClient.public_instance_methods(false).sort
      SEAM_METHODS.each do |name|
        assert_equal StsClient.instance_method(name).parameters, FakeGoogleStsClient.instance_method(name).parameters,
                     "#{name} differs"
      end
    end

    test "the fake returns the real client's value objects" do
      fake = FakeGoogleStsClient.new
      token = fake.service_account_token(service_account_email: ACCOUNT, federated_token: "f", scopes: [ "s" ],
                                         lifetime_seconds: 900)

      assert_instance_of StsClient::AccessToken, token
      assert_instance_of StsClient::TokenInfo, fake.tokeninfo(token.token)
    end

    test "the token exchange sends the provider as the audience and returns the federated token" do
      stub = stub_request(:post, StsClient::STS_URL)
             .with(body: hash_including("grant_type" => "urn:ietf:params:oauth:grant-type:token-exchange",
                                        "audience" => "//iam.googleapis.com/#{PROVIDER}",
                                        "subject_token_type" => "urn:ietf:params:oauth:token-type:jwt",
                                        "requested_token_type" => "urn:ietf:params:oauth:token-type:access_token",
                                        "subject_token" => "jwt"))
             .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                        body: { access_token: "ya29.d.federated", token_type: "Bearer", expires_in: 3599,
                                issued_token_type: "urn:ietf:params:oauth:token-type:access_token" }.to_json)

      assert_equal "ya29.d.federated", StsClient.new.federated_token(provider: PROVIDER, subject_token: "jwt")
      assert_requested stub
    end

    {
      [ "invalid_grant", "The audience in ID Token [https://iam.googleapis.com/x] does not match the expected audience." ] =>
        IdentityTokenError,
      [ "unauthorized_client", "The mapped attribute 'attribute.workflow' must be of type STRING." ] => IdentityTokenError,
      [ "invalid_grant", "Unable to retrieve the public keys from the discovery document." ] => IssuerUnreachableError
    }.each do |(code, description), error_class|
      test "STS #{code} \"#{description.truncate(40)}\" comes out as #{error_class.name.demodulize}" do
        stub_request(:post, StsClient::STS_URL)
          .to_return(status: 400, headers: { "Content-Type" => "application/json" },
                     body: { error: code, error_description: description }.to_json)

        error = assert_raises(error_class) { StsClient.new.federated_token(provider: PROVIDER, subject_token: "jwt") }
        assert_equal code, error.google_code
        assert_equal description, error.message
      end
    end

    test "STS failing on its side, or not answering, is the provider's error" do
      stub_request(:post, StsClient::STS_URL).to_return(status: 503, body: "")
      assert_raises(ProviderError) { StsClient.new.federated_token(provider: PROVIDER, subject_token: "jwt") }

      stub_request(:post, StsClient::STS_URL).to_timeout
      assert_raises(ProviderError) { StsClient.new.federated_token(provider: PROVIDER, subject_token: "jwt") }
    end

    test "generateAccessToken asks for the scopes and lifetime with the federated token" do
      stub = stub_request(:post, IAM_URL)
             .with(headers: { "Authorization" => "Bearer ya29.d.federated" },
                   body: { scope: [ "https://www.googleapis.com/auth/spreadsheets" ], lifetime: "900s" }.to_json)
             .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                        body: { accessToken: "ya29.c.account", expireTime: "2026-12-04T13:00:00Z" }.to_json)

      token = StsClient.new.service_account_token(service_account_email: ACCOUNT, federated_token: "ya29.d.federated",
                                                  scopes: [ "https://www.googleapis.com/auth/spreadsheets" ],
                                                  lifetime_seconds: 900)

      assert_requested stub
      assert_equal "ya29.c.account", token.token
      assert_equal Time.utc(2026, 12, 4, 13, 0, 0), token.expires_at
    end

    {
      [ 403, "PERMISSION_DENIED",
        "Permission 'iam.serviceAccounts.getAccessToken' denied on resource (or it may not exist)." ] => TrustError,
      [ 403, "PERMISSION_DENIED",
        "IAM Service Account Credentials API has not been used in project 123456789 before or it is disabled." ] =>
        ConfigurationError,
      [ 400, "INVALID_ARGUMENT", "Scope 'drive' is not valid." ] => ConfigurationError,
      [ 503, "UNAVAILABLE", "The service is currently unavailable." ] => ProviderError
    }.each do |(status, code, message), error_class|
      test "IAM Credentials #{status} \"#{message.truncate(40)}\" comes out as #{error_class.name.demodulize}" do
        stub_request(:post, IAM_URL)
          .to_return(status: status, headers: { "Content-Type" => "application/json" },
                     body: { error: { code: status, message: message, status: code } }.to_json)

        error = assert_raises(error_class) do
          StsClient.new.service_account_token(service_account_email: ACCOUNT, federated_token: "f", scopes: [ "s" ],
                                              lifetime_seconds: 900)
        end
        assert_equal code, error.google_code
        assert_equal message, error.message
      end
    end

    test "tokeninfo names the account and the scopes the token carries" do
      stub_request(:post, StsClient::TOKENINFO_URL)
        .with(body: { "access_token" => "ya29.c.account" })
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { azp: "1077", aud: "1077", exp: "1764853200", expires_in: "3599", email: ACCOUNT,
                           email_verified: "true", access_type: "online",
                           scope: "https://www.googleapis.com/auth/spreadsheets https://www.googleapis.com/auth/userinfo.email" }.to_json)

      info = StsClient.new.tokeninfo("ya29.c.account")

      assert_equal ACCOUNT, info.email
      assert_equal %w[https://www.googleapis.com/auth/spreadsheets https://www.googleapis.com/auth/userinfo.email], info.scopes
      assert_equal 3599, info.expires_in
    end

    test "tokeninfo refusing the token is the provider's error" do
      stub_request(:post, StsClient::TOKENINFO_URL)
        .to_return(status: 400, headers: { "Content-Type" => "application/json" },
                   body: { error: "invalid_token", error_description: "Invalid Value" }.to_json)

      error = assert_raises(ProviderError) { StsClient.new.tokeninfo("ya29.gone") }
      assert_equal "invalid_token", error.google_code
    end
  end
end
