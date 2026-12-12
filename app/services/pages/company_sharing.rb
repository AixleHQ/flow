# frozen_string_literal: true

module Pages
  # A page a project shares with its whole company (docs/design/interactive-pages.md §6.13):
  # the company's own members read it on the pages domain through a signed canvas address,
  # never with the page's password.
  module CompanySharing
    module_function

    def unavailable_reason(page)
      return "Pages are off in its project" unless Availability.enabled_for?(page.project)
      return "Taken down" if page.taken_down?
      return "Disabled" if page.off?
      return "Expired" if page.expired?
      return "Not published yet" unless page.latest_version.to_i.positive?

      nil
    end

    def open_url(page)
      Urls.canvas_url(page, page.latest_version)
    end
  end
end
