# frozen_string_literal: true

module Pages
  # Addresses on the pages domain and the HMAC signatures `pages` checks
  # (docs/design/interactive-pages.md §6.1, §6.5). The formats are a contract with
  # the `pages` service (pages/internal/signing): change both or neither.
  module Urls
    CANVAS_TTL = 4.hours
    APP_ENTRY_TTL = 2.minutes

    module_function

    def enabled?
      domain.present? && Settings.pages.signing_key.present?
    end

    def domain = Settings.pages.domain.to_s
    def scheme = Settings.pages.scheme.presence || "https"

    def page_url(page)
      "#{scheme}://#{page.public_id}.#{domain}/"
    end

    def canvas_origin(page)
      "#{scheme}://#{page.public_id}-c.#{domain}"
    end

    def app_origin(page)
      "#{scheme}://#{page.public_id}-app.#{domain}"
    end

    # The live app's entry link: `pages` swaps it for the app origin's own cookie, so it
    # only has to live until the frame loads it.
    def app_entry_url(page, expires_in: APP_ENTRY_TTL, now: Time.current)
      exp = (now + expires_in).to_i
      "#{app_origin(page)}/_flow/enter/#{exp}.#{sign("app|#{page.public_id}|#{exp}")}"
    end

    # A signed address of one version's folder, for Flow's own screens; the
    # visitors' chat gets the same from `pages`.
    def canvas_url(page, version_number, path: "index.html", expires_in: CANVAS_TTL, now: Time.current)
      exp = (now + expires_in).to_i
      sig = sign("canvas|#{page.public_id}|#{version_number}|#{exp}")
      "#{canvas_origin(page)}/v/#{version_number}/#{exp}.#{sig}/#{path}"
    end

    def frame_src
      return [] unless enabled?

      host = domain.split(":").first
      port = domain.include?(":") ? ":#{domain.split(':').last}" : ""
      [ "#{scheme}://*.#{host}#{port}" ]
    end

    def sign(message)
      key = Settings.pages.signing_key.to_s
      raise ArgumentError, "pages.signing_key is not set" if key.blank?

      Base64.urlsafe_encode64(OpenSSL::HMAC.digest("SHA256", key, message), padding: false)
    end
  end
end
