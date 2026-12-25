# frozen_string_literal: true

module RuboCop
  module Cop
    module Api
      # Bans rendering a JSON error as `{ error: ... }` or `{ errors: [...] }`.
      #
      # Every JSON error the app sends is `{ code, message, details? }`, rendered by
      # `render_json_error` or `render_record_errors`
      # (app/controllers/concerns/json_error_rendering.rb). The frontend reads only
      # those fields, so an `error` body reaches the person as "Request failed (422)".
      # The endpoints whose clients parse another shape are excluded in .rubocop.yml.
      class ErrorBodyShape < Base
        MSG = "Render a JSON error with render_json_error (code, message, details), not an `%<key>s` body. " \
              "See \"Errors\" in docs/reference/api.md."
        RESTRICT_ON_SEND = %i[render].freeze
        ERROR_KEYS = %w[error errors].freeze

        def on_send(node)
          node.arguments.select(&:hash_type?).each do |options|
            options.pairs.each do |pair|
              next unless key_name(pair) == "json" && pair.value.hash_type?

              error_pair = pair.value.pairs.find { |body_pair| ERROR_KEYS.include?(key_name(body_pair)) }
              add_offense(error_pair, message: format(MSG, key: key_name(error_pair))) if error_pair
            end
          end
        end

        private

        def key_name(pair)
          pair.key.value.to_s if %i[sym str].include?(pair.key.type)
        end
      end
    end
  end
end
