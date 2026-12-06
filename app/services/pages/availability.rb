# frozen_string_literal: true

module Pages
  # Everything is off unless configured (decision 12): the pages domain, then the
  # company's switch, then the project's.
  module Availability
    module_function

    def enabled_for?(project)
      return false unless project && Urls.enabled?

      project.company&.interactive_pages_enabled? && project.interactive_pages_enabled? ? true : false
    end

    def refusal(project)
      return "Pages are not configured on this installation (no pages domain)." unless Urls.enabled?
      return "Interactive pages are off for this company (Company settings)." unless project&.company&.interactive_pages_enabled?
      return "Interactive pages are off for this project (Project settings)." unless project.interactive_pages_enabled?

      nil
    end
  end
end
