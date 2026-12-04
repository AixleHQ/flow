# frozen_string_literal: true

require "test_helper"

class Web::SearchIndexingTest < ActionDispatch::IntegrationTest
  setup do
    OpenSourceRepository.stubs(:changelog).returns("# Changelog\n")
    create_catalog_template
  end

  def with_mode(mode)
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: mode))
  end

  test "where we host, the docs, the changelog and the template catalog are open to search engines" do
    with_mode(Deployment::SAAS)

    [ docs_path, docs_page_path("quick-start"), changelog_path, templates_path,
      template_path("acme", "dev-team-sdlc") ].each do |path|
      get path

      assert_response :success, path
      assert_nil response.headers["X-Robots-Tag"], path
    end
  end

  test "where we host, the landing page and the app's own pages stay out of search" do
    with_mode(Deployment::SAAS)

    [ root_path, login_path, new_password_reset_path,
      install_template_path("acme", "dev-team-sdlc", version: 3) ].each do |path|
      get path

      assert_equal "noindex", response.headers["X-Robots-Tag"], path
    end
  end

  test "an installation other than ours keeps every page out of search" do
    [ Deployment::SELF_HOSTED, Deployment::AWS_MARKETPLACE ].each do |mode|
      with_mode(mode)

      [ root_path, docs_path, changelog_path, templates_path ].each do |path|
        get path

        assert_equal "noindex", response.headers["X-Robots-Tag"], "#{mode} #{path}"
      end
    end
  end
end
