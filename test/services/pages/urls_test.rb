# frozen_string_literal: true

require "test_helper"

module Pages
  class UrlsTest < ActiveSupport::TestCase
    setup do
      @page = create(:page)
    end

    test "a canvas address names the version and an expiry, signed with the key the pages service shares" do
      now = Time.utc(2026, 12, 5, 10)
      exp = (now + Urls::CANVAS_TTL).to_i

      url = Urls.canvas_url(@page, 3, now: now)

      signature = Base64.urlsafe_encode64(
        OpenSSL::HMAC.digest("SHA256", "test-pages-signing-key", "canvas|#{@page.public_id}|3|#{exp}"), padding: false
      )
      assert_equal "https://#{@page.public_id}-c.pages.test/v/3/#{exp}.#{signature}/index.html", url
    end

    test "the live app's entry link names an expiry two minutes on, signed the way the pages service checks it" do
      now = Time.utc(2026, 12, 6, 10)
      exp = (now + 2.minutes).to_i

      signature = Base64.urlsafe_encode64(
        OpenSSL::HMAC.digest("SHA256", "test-pages-signing-key", "app|#{@page.public_id}|#{exp}"), padding: false
      )
      assert_equal "https://#{@page.public_id}-app.pages.test/_flow/enter/#{exp}.#{signature}", Urls.app_entry_url(@page, now: now)
    end

    test "pages frame from any subdomain of the pages domain, and nothing without one" do
      assert_equal [ "https://*.pages.test" ], Urls.frame_src

      Settings.pages.stubs(:domain).returns("")
      assert_not Urls.enabled?
      assert_empty Urls.frame_src
      assert_equal "Pages are not configured on this installation (no pages domain).", Availability.refusal(@page.project)
      assert_not Availability.enabled_for?(@page.project)
    end

    test "availability needs the company's switch and then the project's" do
      company = @page.project.company

      assert_match(/off for this company/, Availability.refusal(@page.project))
      company.update!(interactive_pages_enabled: true)
      assert_match(/off for this project/, Availability.refusal(@page.project))
      @page.project.update!(interactive_pages_enabled: true)
      assert_nil Availability.refusal(@page.project)
      assert Availability.enabled_for?(@page.project)
    end
  end
end
