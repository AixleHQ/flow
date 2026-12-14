# frozen_string_literal: true

module Notifications
  # Tells the person in their Inbox each time one of Aixle's own apps is allowed to use their
  # account. Any program on their computer can present itself as Aixle Work (a desktop app has
  # no secret to prove who it is, RFC 8252 §8.6), so this is how a sign-in nobody asked for is
  # noticed. The client API does not let an app mark it read or archive it.
  module AppSignIns
    KIND = "app.signed_in"
    BROWSERS = [ [ "Edg/", "Edge" ], [ "Firefox/", "Firefox" ], [ "Chrome/", "Chrome" ], [ "Safari/", "Safari" ] ].freeze
    SYSTEMS = [ [ "iPhone", "iOS" ], [ "iPad", "iPadOS" ], [ "Android", "Android" ], [ "Mac OS X", "macOS" ],
                [ "Windows", "Windows" ], [ "Linux", "Linux" ] ].freeze

    module_function

    def notify(user, app:, ip:, user_agent:)
      return if NotificationPreference.exists?(user: user, kind: KIND, enabled: false)

      Notification.create!(user: user, kind: KIND, last_occurred_at: Time.current,
                           params: { "app" => app, "device" => device(user_agent), "ip" => ip.presence })
      Notifications.broadcast([ user.id ])
    rescue StandardError => e
      Notifications.report(e, "app sign-in")
    end

    def device(user_agent)
      agent = user_agent.to_s
      browser = BROWSERS.find { |token, _| agent.include?(token) }&.last
      system = SYSTEMS.find { |token, _| agent.include?(token) }&.last
      return "A browser on #{system}" if browser.nil? && system
      return nil if browser.nil?

      system ? "#{browser} on #{system}" : browser
    end
  end
end
