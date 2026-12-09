# frozen_string_literal: true

# Needs attention inside the agency console: the same feed as /attention, over the
# agency's clients only, so the console's people stay in its shell.
class Web::Agency::AttentionController < Web::Agency::ApplicationController
  def show
    feed = Attention::Feed.new(current_user, company_ids: @agency.clients.pluck(:id))
    render inertia: "Attention/Index", props: { items: feed.to_a }
  end
end
