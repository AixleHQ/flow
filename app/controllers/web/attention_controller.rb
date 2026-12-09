# frozen_string_literal: true

# Attention across every workspace the person is in (docs/design/agency-partners.md
# §6.5), each item linking into its workspace.
class Web::AttentionController < Web::ApplicationController
  layout "inertia"

  before_action -> { redirect_to login_path unless signed_in? }

  def index
    feed = Attention::Feed.new(current_user)
    render inertia: "Attention/Index", props: { items: feed.to_a }
  end
end
