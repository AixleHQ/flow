# frozen_string_literal: true

require "test_helper"

module Api
  module V1
    module Internal
      class WsAuthControllerTest < ActionController::TestCase
        setup do
          @company = create(:company)
          @user = create(:user, company: @company)
          @session = create(:terminal_session, user: @user, state: "ready")

          Rails.logger.stubs(:info)
          Rails.logger.stubs(:warn)
          Rails.logger.stubs(:error)
        end

        # == Route Token Extraction Tests ==

        test "refuses a service worker's script, even to the session's owner" do
          sign_in @user
          request.headers["X-Forwarded-Uri"] = "/t/#{@session.route_token}/ide/sw.js"
          request.headers["Service-Worker"] = "script"

          get :show

          assert_response :forbidden
          assert_nil response.headers["X-User-Id"]
        end

        test "returns bad_request when X-Forwarded-Uri is missing" do
          sign_in @user

          get :show

          assert_response :bad_request
        end

        test "returns bad_request when route_token cannot be extracted" do
          sign_in @user
          request.headers["X-Forwarded-Uri"] = "/invalid/path"

          get :show

          assert_response :bad_request
        end

        test "extracts route_token from /t/{token}/tty/ws path" do
          sign_in @user
          request.headers["X-Forwarded-Uri"] = "/t/#{@session.route_token}/tty/ws"

          get :show

          assert_response :ok
        end

        test "extracts route_token from /t/{token}/fs path" do
          sign_in @user
          request.headers["X-Forwarded-Uri"] = "/t/#{@session.route_token}/fs/files"

          get :show

          assert_response :ok
        end

        # == Session Lookup Tests ==

        test "returns not_found when session does not exist" do
          sign_in @user
          # Use valid hex format that doesn't match any session
          request.headers["X-Forwarded-Uri"] = "/t/abcdef123456789012345678901234567890/tty/ws"

          get :show

          assert_response :not_found
        end

        # == Authentication Tests ==

        test "returns unauthorized when user not authenticated" do
          request.headers["X-Forwarded-Uri"] = "/t/#{@session.route_token}/tty/ws"

          get :show

          assert_response :unauthorized
        end

        # == Authorization Tests ==

        test "returns forbidden when user does not own session" do
          other_user = create(:user, company: @company)
          sign_in other_user
          request.headers["X-Forwarded-Uri"] = "/t/#{@session.route_token}/tty/ws"

          get :show

          assert_response :forbidden
        end

        # == Session State Tests ==

        test "returns forbidden when session is pending" do
          pending_session = create(:terminal_session, user: @user)
          sign_in @user
          request.headers["X-Forwarded-Uri"] = "/t/#{pending_session.route_token}/tty/ws"

          get :show

          assert_response :forbidden
        end

        test "returns forbidden when session is collected" do
          collected_session = create(:terminal_session, :collected, user: @user)
          sign_in @user
          request.headers["X-Forwarded-Uri"] = "/t/#{collected_session.route_token}/tty/ws"

          get :show

          assert_response :forbidden
        end

        test "allows access to ready session" do
          ready_session = create(:terminal_session, user: @user, state: "ready")
          sign_in @user
          request.headers["X-Forwarded-Uri"] = "/t/#{ready_session.route_token}/tty/ws"

          get :show

          assert_response :ok
        end

        test "allows access when session is ready" do
          sign_in @user
          request.headers["X-Forwarded-Uri"] = "/t/#{@session.route_token}/tty/ws"

          get :show

          assert_response :ok
        end

        # == Response Headers Tests ==

        test "sets X-User-Id header on success" do
          sign_in @user
          request.headers["X-Forwarded-Uri"] = "/t/#{@session.route_token}/tty/ws"

          get :show

          assert_response :ok
          assert_equal @user.id.to_s, response.headers["X-User-Id"]
        end

        test "sets X-Session-Id header on success" do
          sign_in @user
          request.headers["X-Forwarded-Uri"] = "/t/#{@session.route_token}/tty/ws"

          get :show

          assert_response :ok
          assert_equal @session.id.to_s, response.headers["X-Session-Id"]
        end

        # == Credential forwarding ==
        #
        # Traefik replaces the proxied request's Cookie header with the one this
        # answer carries, so the answer decides what the agent container sees.

        test "forwards only the container's own cookies, never the Rails session" do
          sign_in @user
          cookies["_aixle_session"] = "session-cookie-value"
          cookies["vscode-tkn"] = "ide-token"
          cookies["other"] = "x"
          request.headers["X-Forwarded-Uri"] = "/t/#{@session.route_token}/ide/"

          get :show

          assert_response :ok
          assert_equal "vscode-tkn=ide-token", response.headers["Cookie"]
        end

        test "answers without a Cookie header when the browser sent no container cookie" do
          sign_in @user
          cookies["_aixle_session"] = "session-cookie-value"
          request.headers["X-Forwarded-Uri"] = "/t/#{@session.route_token}/tty/ws"

          get :show

          assert_response :ok
          assert_nil response.headers["Cookie"]
        end
      end
    end
  end
end
