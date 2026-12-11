# frozen_string_literal: true

module Feedback
  # A post to the feedback channel about what a company did — joined, started
  # paying, changed its workers — so the team sees it and can reach out. Only
  # where that channel is configured, which is also what keeps it quiet
  # everywhere else.
  module Announcement
    module_function

    # The text is built inside, so nothing is read where the channel is not
    # configured.
    #
    # Never raises: what it reports has already happened, and the announcement
    # failing must not turn that into an error.
    def later(context = {})
      return unless SlackChannel.configured?

      text = yield
      SlackPostJob.perform_later(text) if text
    rescue StandardError => e
      Rails.error.report(e, handled: true, context: context)
    end

    def text(title, fields)
      lines = fields.compact_blank.map { |label, value| "*#{label}:* #{SlackChannel.escape(value)}" }
      [ "*#{SlackChannel.escape(title)}*", *lines ].join("\n")
    end

    def person(user) = user && "#{user.name} (#{user.email})"

    def tenant_since(company)
      days = (Date.current - company.created_at.to_date).to_i
      "#{company.created_at.utc.strftime('%Y-%m-%d')} (#{days} #{'day'.pluralize(days)} ago)"
    end
  end
end
