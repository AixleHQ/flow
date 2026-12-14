# frozen_string_literal: true

# The client ID metadata document of each of Aixle's own apps
# (MCPAuth::FirstPartyClients). Aixle resolves these clients without fetching
# it; it is here for the apps and for anyone checking what they registered.
class MCPAuth::ClientDocumentsController < ActionController::API
  before_action { expires_in 5.minutes, public: true }

  def show
    return head(:not_found) unless MCPAuth::FirstPartyClients::CLIENTS.key?(params[:id])

    render json: MCPAuth::FirstPartyClients.document(params[:id])
  end
end
