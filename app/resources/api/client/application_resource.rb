# frozen_string_literal: true

module Api
  module Client
    # What the client API answers with (docs/design/client-api.md): snake_case
    # under `data`, the list's counts and cursor under `meta`. Unlike
    # ApplicationResource it is not camelCased for the Inertia frontend and not a
    # Typelizer type: Aixle's own apps are its readers, and `v1` is their contract.
    class ApplicationResource
      include Alba::Resource
      include Rails.application.routes.url_helpers

      root_key :data, :data

      private

      def absolute_url(path) = path && "#{Settings.protocol}://#{Settings.domain}#{path}"
    end
  end
end
