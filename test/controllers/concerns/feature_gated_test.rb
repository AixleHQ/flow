# frozen_string_literal: true

require "test_helper"

# `requires_feature` (FeatureGated): a 404 while the flag is off, scoped to the
# actions it names, a company-scoped flag read for the current company, and at
# its global value when nobody is signed in, and a project-scoped flag read for
# the project of a project page. The runners request tests cover it on real
# controllers.
class FeatureGatedTest < ActionDispatch::IntegrationTest
  class GatedController < ActionController::Base
    include FeatureGated

    requires_feature :external_runners
    requires_feature :coder_reap, only: :reaping

    def index = head(:ok)
    def reaping = head(:ok)

    private

    # Stand-ins for AuthConcern: the test names the company in a header.
    def signed_in? = request.headers["X-Company-Id"].present?
    def current_company = Company.find(request.headers["X-Company-Id"])
    # The base ApplicationController's default.
    def feature_project = nil
  end

  # Stand-ins for AuthConcern and a project page. A project the signed-in company
  # does not own is "not found", as Project.for_user makes it for a user who cannot open it.
  module SignedInAs
    private

    def signed_in? = request.headers["X-Company-Id"].present?
    def current_company = Company.find(request.headers["X-Company-Id"])
    def feature_project = nil
  end

  class ProjectPageController < ActionController::Base
    include FeatureGated
    include SignedInAs

    requires_feature :board_ai_summary

    def index = head(:ok)

    private

    def feature_project
      Project.where(company_id: current_company.id).find_by(id: request.headers["X-Project-Id"])
    end
  end

  # A company-level page: the base controller's feature_project, which is nil.
  class CompanyPageController < ActionController::Base
    include FeatureGated
    include SignedInAs

    requires_feature :board_ai_summary

    def index = head(:ok)
  end

  setup { @company = create(:company) }

  def draw_gated_routes(&)
    with_routing do |set|
      set.draw do
        get "gated", to: "feature_gated_test/gated#index"
        get "gated/reaping", to: "feature_gated_test/gated#reaping"
      end
      yield
    end
  end

  def get_as_company(path, company = @company) = get(path, headers: { "X-Company-Id" => company.id.to_s })

  test "a browser is shown the not-found page, anything else an empty 404" do
    with_feature(:external_runners, false) do
      draw_gated_routes do
        get "/gated"
        assert_response :not_found
        assert_select "h1", "Page not found"

        get "/gated", headers: { "Accept" => "application/json" }
        assert_response :not_found
        assert_empty response.body
      end
    end
  end

  test "a company-scoped flag is read for the current company" do
    other = create(:company)
    with_feature(:external_runners, true, company: @company) do
      draw_gated_routes do
        get_as_company "/gated"
        assert_response :ok
        get_as_company "/gated", other
        assert_response :not_found
      end
    end
  end

  test "without a session a company-scoped flag is read at its global value, so the gate fails closed" do
    with_feature(:external_runners, false) do
      # A company override does not reach a request that has no company.
      with_feature(:external_runners, true, company: @company) do
        draw_gated_routes do
          get "/gated"
          assert_response :not_found
        end
      end
    end
    with_feature(:external_runners, true) do
      draw_gated_routes do
        get "/gated"
        assert_response :ok
      end
    end
  end

  test "only: limits a flag to the actions it names, and a global flag ignores the company" do
    with_feature(:external_runners, true, company: @company) do
      with_feature(:coder_reap, false) do
        draw_gated_routes do
          get_as_company "/gated"
          assert_response :ok
          get_as_company "/gated/reaping"
          assert_response :not_found
        end
      end
      with_feature(:coder_reap, true) do
        draw_gated_routes do
          get_as_company "/gated/reaping"
          assert_response :ok
        end
      end
    end
  end

  def draw_project_routes(&)
    with_routing do |set|
      set.draw do
        get "project_page", to: "feature_gated_test/project_page#index"
        get "company_page", to: "feature_gated_test/company_page#index"
      end
      yield
    end
  end

  def get_project_page(project, company = @company)
    get("/project_page", headers: { "X-Company-Id" => company.id.to_s, "X-Project-Id" => project.id.to_s })
  end

  def get_company_page = get("/company_page", headers: { "X-Company-Id" => @company.id.to_s })

  test "a project override beats the company override on a project page, on or off" do
    project = create(:project, :standalone, company: @company)
    sibling = create(:project, :standalone, company: @company)

    with_project_flag_registry do
      draw_project_routes do
        with_feature(:board_ai_summary, false, company: @company) do
          with_feature(:board_ai_summary, true, project: project) do
            get_project_page project
            assert_response :ok
            get_project_page sibling
            assert_response :not_found
          end
        end

        with_feature(:board_ai_summary, true, company: @company) do
          with_feature(:board_ai_summary, false, project: project) do
            get_project_page project
            assert_response :not_found
            get_project_page sibling
            assert_response :ok
          end
        end
      end
    end
  end

  test "a company-level page skips the project layer" do
    project = create(:project, :standalone, company: @company)

    with_project_flag_registry do
      draw_project_routes do
        with_feature(:board_ai_summary, true, project: project) do
          with_feature(:board_ai_summary, false, company: @company) do
            get_company_page
            assert_response :not_found
          end
        end

        with_feature(:board_ai_summary, false, project: project) do
          with_feature(:board_ai_summary, true, company: @company) do
            get_company_page
            assert_response :ok
          end
        end
      end
    end
  end

  test "a project the company does not own is read without the project" do
    foreign = create(:project, :standalone)

    with_project_flag_registry do
      draw_project_routes do
        with_feature(:board_ai_summary, true, project: foreign) do
          with_feature(:board_ai_summary, false, company: @company) do
            get_project_page foreign
            assert_response :not_found
          end
        end

        with_feature(:board_ai_summary, false, project: foreign) do
          with_feature(:board_ai_summary, true, company: @company) do
            get_project_page foreign
            assert_response :ok
          end
        end
      end
    end
  end
end
