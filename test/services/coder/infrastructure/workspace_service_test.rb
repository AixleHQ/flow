# frozen_string_literal: true

require "test_helper"

module Coder
  class WorkspaceServiceTest < ActiveSupport::TestCase
    setup do
      resolve_hosts_publicly!
      @company     = create(:company)
      @user        = create(:user, :admin, company: @company)
      @integration = create(:integration, :coder, :active, company: @company, connected_by: @user)
      @service     = Coder::Infrastructure::WorkspaceService.new(@integration)
      @base        = @integration.coder_url
    end

    def stub_get(path, body, status: 200)
      stub_request(:get, "#{@base}#{path}")
        .to_return(status: status, body: body.to_json, headers: { "Content-Type" => "application/json" })
    end

    def stub_post(path, body, status: 201)
      stub_request(:post, "#{@base}#{path}")
        .to_return(status: status, body: body.to_json, headers: { "Content-Type" => "application/json" })
    end

    test "list returns workspaces filtered by prefix" do
      stub_get("/api/v2/workspaces", {
        workspaces: [
          { id: "u1", name: "aixle-prod-1" },
          { id: "u2", name: "aixle-prod-2" },
          { id: "u3", name: "other" }
        ]
      })

      result = @service.list(prefix: "aixle-prod")
      assert_equal %w[aixle-prod-1 aixle-prod-2], result.map { |w| w["name"] }
    end

    test "list keeps the pool of its prefix: a nested prefix and hand-made names are not in it" do
      stub_get("/api/v2/workspaces", {
        workspaces: [
          { id: "u1", name: "aixle-1a2b3c4d" },
          { id: "u2", name: "aixle-r-1a2b3c4d" },
          { id: "u3", name: "aixle-prod-a-b" },
          { id: "u4", name: "Aixle-FFFF" }
        ]
      })

      assert_equal %w[aixle-1a2b3c4d Aixle-FFFF], @service.list(prefix: "aixle").map { |w| w["name"] }
      assert_equal %w[aixle-r-1a2b3c4d], @service.list(prefix: "aixle-r").map { |w| w["name"] }
    end

    test "list(own: true) asks Coder only for the token owner's workspaces" do
      own = stub_request(:get, "#{@base}/api/v2/workspaces")
              .with(query: { q: "owner:me" })
              .to_return(status: 200, body: { workspaces: [ { id: "u1", name: "aixle-prod-1" } ] }.to_json,
                         headers: { "Content-Type" => "application/json" })

      result = @service.list(prefix: "aixle-prod", own: true)

      assert_equal %w[aixle-prod-1], result.map { |w| w["name"] }
      assert_requested own
    end

    test "list raises OperationError on non-200" do
      stub_request(:get, "#{@base}/api/v2/workspaces").to_return(status: 500)
      assert_raises(Coder::Errors::OperationError) { @service.list }
    end

    test "start returns the build hash" do
      stub_post("/api/v2/workspaces/u1/builds", { id: "build-1", job: { status: "running" } })
      build = @service.start("u1")
      assert_equal "build-1", build["id"]
    end

    # Coder models destruction as a build transition, not an HTTP DELETE.
    test "delete posts a delete-transition build" do
      request = stub_request(:post, "#{@base}/api/v2/workspaces/u1/builds")
                  .with(body: { transition: "delete" }.to_json)
                  .to_return(
                    status: 201,
                    body: { id: "build-del", transition: "delete", job: { status: "pending" } }.to_json,
                    headers: { "Content-Type" => "application/json" }
                  )

      build = @service.delete("u1")

      assert_equal "build-del", build["id"]
      assert_requested request
    end

    test "orphan delete posts an orphaned delete-transition build" do
      request = stub_request(:post, "#{@base}/api/v2/workspaces/u1/builds")
                  .with(body: { transition: "delete", orphan: true }.to_json)
                  .to_return(status: 201, body: { id: "build-del" }.to_json)

      @service.delete("u1", orphan: true)

      assert_requested request
    end

    test "delete raises OperationError when the build is refused" do
      stub_request(:post, "#{@base}/api/v2/workspaces/u1/builds").to_return(status: 409)

      err = assert_raises(Coder::Errors::OperationError) { @service.delete("u1") }
      assert_match(/build \(delete\) failed/, err.message)
    end

    test "await_build returns when the job succeeds" do
      stub_get("/api/v2/workspacebuilds/build-1", { id: "build-1", job: { status: "succeeded" } })
      build = @service.await_build("build-1", timeout: 1, interval: 0)
      assert_equal "succeeded", build["job"]["status"]
    end

    test "await_build raises on failed job with the provisioner's error" do
      stub_get("/api/v2/workspacebuilds/build-1", {
        id: "build-1", job: { status: "failed", error: "terraform apply: InsufficientInstanceCapacity" }
      })

      err = assert_raises(Coder::Errors::OperationError) do
        @service.await_build("build-1", timeout: 1, interval: 0)
      end
      assert_equal "build build-1 failed: status=failed — terraform apply: InsufficientInstanceCapacity", err.message
    end

    test "create_workspace failure carries Coder's explanation without the session token" do
      token = @integration.credentials_data["session_token"]
      stub_post("/api/v2/users/#{@integration.coder_user_id}/workspaces",
                { message: "Unable to create workspace.", detail: "rejected token #{token}" }, status: 400)

      err = assert_raises(Coder::Errors::OperationError) do
        @service.create_workspace(name: "aixle-prod-1", template_id: "tpl-1")
      end

      assert_match(/HTTP 400 — Unable to create workspace\. \(rejected token \[REDACTED\]\)/, err.message)
      assert_no_match(/#{Regexp.escape(token)}/, err.message)
    end

    test "redacts the session token from network error messages" do
      stub_request(:get, "#{@base}/api/v2/workspaces").to_raise(
        Faraday::ConnectionFailed.new("kaboom #{@integration.credentials_data['session_token']}")
      )

      err = assert_raises(Coder::Errors::OperationError) { @service.list }
      assert_match(/\[REDACTED\]/, err.message)
      assert_no_match(/#{Regexp.escape(@integration.credentials_data['session_token'])}/, err.message)
    end

    test "status reads one workspace by name" do
      request = stub_get("/api/v2/users/me/workspace/aixle-prod-1", {
        id: "u1", name: "aixle-prod-1",
        latest_build: { id: "b1", transition: "start", job: { status: "succeeded" },
                        resources: [ { agents: [ { status: "connected" } ] } ] }
      })

      status = @service.status("aixle-prod-1")

      assert status.running?
      assert status.connected?
      assert_requested request, times: 1
    end

    test "status of a workspace Coder does not know, or has deleted, is deleted" do
      stub_get("/api/v2/users/me/workspace/gone-1", { message: "Not found" }, status: 404)
      stub_get("/api/v2/users/me/workspace/gone-2", { message: "Workspace was deleted" }, status: 410)

      assert @service.status("gone-1").deleted?
      assert @service.status("gone-2").deleted?
    end

    test "status raises OperationError on any other failure, without the token" do
      stub_get("/api/v2/users/me/workspace/aixle-prod-1", { message: "boom" }, status: 500)

      error = assert_raises(Coder::Errors::OperationError) { @service.status("aixle-prod-1") }
      assert_match(/workspace status failed/, error.message)
    end

    test "ensure_started_async starts a stopped workspace and does not wait" do
      request = stub_post("/api/v2/workspaces/u1/builds", { id: "build-1", job: { status: "pending" } })
      workspace = { "id" => "u1", "latest_build" => { "transition" => "stop", "job" => { "status" => "succeeded" } } }

      build = @service.ensure_started_async(workspace)

      assert_equal "build-1", build["id"]
      assert_requested request, times: 1
    end

    test "ensure_started_async returns the start build already in flight instead of starting again" do
      workspace = { "id" => "u1",
                    "latest_build" => { "id" => "build-7", "transition" => "start", "job" => { "status" => "running" } } }

      assert_equal({ "id" => "build-7" }, @service.ensure_started_async(workspace))
      assert_not_requested :post, %r{/builds}
    end

    test "ensure_started_async returns nil for a running workspace" do
      workspace = { "id" => "u1", "latest_build" => { "transition" => "start", "job" => { "status" => "succeeded" } } }

      assert_nil @service.ensure_started_async(workspace)
      assert_not_requested :post, %r{/builds}
    end

    test "a refusal for quota raises QuotaError, which is an OperationError" do
      stub_get("/api/v2/templates", [ { id: "t1", name: "pool" } ])
      stub_post("/api/v2/users/#{@integration.coder_user_id}/workspaces",
                { message: "Quota exceeded", detail: "workspace quota is used up" }, status: 403)

      error = assert_raises(Coder::Errors::QuotaError) do
        @service.create_workspace(name: "aixle-prod-9", template_name: "pool")
      end

      assert_kind_of Coder::Errors::OperationError, error
      assert_match(/Quota exceeded/, error.message)
    end

    test "a refusal for quota on a start build raises QuotaError" do
      stub_post("/api/v2/workspaces/u1/builds", { message: "Over quota" }, status: 429)

      assert_raises(Coder::Errors::QuotaError) { @service.start("u1") }
    end

    test "a refusal that does not mention quota stays an OperationError" do
      stub_get("/api/v2/templates", [ { id: "t1", name: "pool" } ])
      stub_post("/api/v2/users/#{@integration.coder_user_id}/workspaces",
                { message: "Missing required parameter", detail: "region" }, status: 403)

      error = assert_raises(Coder::Errors::OperationError) do
        @service.create_workspace(name: "aixle-prod-9", template_name: "pool")
      end

      assert_not_kind_of Coder::Errors::QuotaError, error
    end

    NOW = Time.utc(2030, 1, 1, 8)
    LEASE = 60.minutes
    RENEW_BELOW = 40.minutes
    MIN_AHEAD = 30.minutes

    def stub_workspace(deadline: nil, max_deadline: nil, transition: "start", job: "succeeded")
      build = { "transition" => transition, "job" => { "status" => job },
                "deadline" => deadline&.iso8601, "max_deadline" => max_deadline&.iso8601 }.compact
      stub_get("/api/v2/users/me/workspace/ws-1", { id: "u1", name: "ws-1", latest_build: build })
    end

    def stub_extend(status: 200, body: { message: "Deadline updated" })
      stub_request(:put, "#{@base}/api/v2/workspaces/u1/extend").to_return(status: status, body: body.to_json)
    end

    def extend_deadline(now: NOW) = @service.extend_deadline("ws-1", lease: LEASE, renew_below: RENEW_BELOW, min_ahead: MIN_AHEAD, now: now)

    test "extend_deadline moves a deadline under 40 minutes away to 60 minutes from now" do
      stub_workspace(deadline: NOW + 39.minutes)
      stub = stub_extend.with(body: { deadline: (NOW + 60.minutes).iso8601 }.to_json)

      assert_equal :extended, extend_deadline
      assert_requested stub
    end

    test "extend_deadline leaves a deadline 40 minutes or more away alone" do
      stub_workspace(deadline: NOW + 41.minutes)
      stub = stub_extend

      assert_equal :current, extend_deadline
      assert_not_requested stub
    end

    test "extend_deadline asks for the max deadline when it is sooner than a lease" do
      stub_workspace(deadline: NOW + 10.minutes, max_deadline: NOW + 45.minutes)
      stub = stub_extend.with(body: { deadline: (NOW + 45.minutes).iso8601 }.to_json)

      assert_equal :extended, extend_deadline
      assert_requested stub
    end

    test "extend_deadline makes no call when the max deadline is under 30 minutes away" do
      stub_workspace(deadline: NOW + 10.minutes, max_deadline: NOW + 25.minutes)
      stub = stub_extend

      assert_equal :at_max_deadline, extend_deadline
      assert_not_requested stub
    end

    test "extend_deadline never moves a deadline back" do
      stub_workspace(deadline: NOW + 35.minutes, max_deadline: NOW + 35.minutes)
      stub = stub_extend

      assert_equal :at_max_deadline, extend_deadline
      assert_not_requested stub
    end

    test "extend_deadline answers manual for a workspace without a deadline" do
      stub_workspace
      stub = stub_extend

      assert_equal :manual, extend_deadline
      assert_not_requested stub
    end

    test "extend_deadline answers not_running for a stopped workspace and gone for an unknown one" do
      stub_workspace(deadline: NOW + 5.minutes, transition: "stop")
      assert_equal :not_running, extend_deadline

      stub_request(:get, "#{@base}/api/v2/users/me/workspace/ws-1").to_return(status: 404, body: "{}")
      assert_equal :gone, extend_deadline
    end

    test "extend_deadline answers refused when Coder answers the move with 400 or 409" do
      stub_workspace(deadline: NOW + 5.minutes)

      [ 400, 409 ].each do |status|
        stub_extend(status: status, body: { message: "Cannot extend workspace" })
        assert_equal :refused, extend_deadline, status
      end
    end

    test "extend_deadline raises OperationError when Coder fails or cannot be reached" do
      stub_workspace(deadline: NOW + 5.minutes)
      stub_extend(status: 500, body: {})
      assert_raises(Coder::Errors::OperationError) { extend_deadline }

      stub_request(:put, "#{@base}/api/v2/workspaces/u1/extend").to_timeout
      assert_raises(Coder::Errors::OperationError) { extend_deadline }

      stub_request(:get, "#{@base}/api/v2/users/me/workspace/ws-1").to_return(status: 401, body: "{}")
      assert_raises(Coder::Errors::OperationError) { extend_deadline }
    end
  end
end
