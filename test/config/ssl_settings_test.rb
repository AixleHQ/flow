# frozen_string_literal: true

require "test_helper"

# A plain-http self-hosted install (PROTOCOL=http) must not mark its cookies Secure: Rails
# sets no Secure cookie on an http request, so nobody could sign in. Every https deployment,
# and one that never set PROTOCOL, keeps both on.
class SslSettingsTest < ActiveSupport::TestCase
  VARIABLES = %w[PROTOCOL ASSUME_SSL FORCE_SSL].freeze

  test "assume_ssl and force_ssl follow PROTOCOL unless set" do
    assert_equal [ true, true ], ssl_settings({})
    assert_equal [ true, true ], ssl_settings("PROTOCOL" => "https")
    assert_equal [ false, false ], ssl_settings("PROTOCOL" => "http")
  end

  test "ASSUME_SSL and FORCE_SSL override PROTOCOL" do
    assert_equal [ true, false ], ssl_settings("PROTOCOL" => "https", "FORCE_SSL" => "false")
    assert_equal [ true, true ], ssl_settings("PROTOCOL" => "http", "ASSUME_SSL" => "true", "FORCE_SSL" => "true")
  end

  private

  def ssl_settings(env)
    saved = VARIABLES.to_h { |name| [ name, ENV.fetch(name, nil) ] }
    VARIABLES.each { |name| env.key?(name) ? ENV[name] = env[name] : ENV.delete(name) }
    app = YAML.safe_load(ERB.new(Rails.root.join("config/settings.yml").read).result, aliases: true)["app"]
    [ app["assume_ssl"], app["force_ssl"] ]
  ensure
    saved.each { |name, value| value.nil? ? ENV.delete(name) : ENV[name] = value }
  end
end
