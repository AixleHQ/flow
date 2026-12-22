# frozen_string_literal: true

module Pages
  # Pages need only the installation's pages domain; every project has them.
  module Availability
    REFUSAL = "Pages are not configured on this installation (no pages domain)."

    module_function

    def refusal
      REFUSAL unless Urls.enabled?
    end
  end
end
