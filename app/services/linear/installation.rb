# frozen_string_literal: true

module Linear
  # The deployment's Linear app as installed in one Linear workspace. Linear
  # keeps one installation per app and workspace: a new authorization replaces
  # its tokens, and a refresh rotates them. So every connection to the
  # workspace through the app, in any project or company, holds the same grant,
  # and each change to it is written to all of them under one lock.
  #
  # The installation acts as one Linear user, the app's, and only connections
  # that act as that user share its grant. A member can strip actor=app from
  # the install link and authorize the app as themselves, with no admin's
  # approval: that grant must neither reach other companies' connections nor
  # receive the app's.
  class Installation
    def initialize(integration)
      @integration = integration
    end

    # Yields the integration and every other app connection to its workspace,
    # locked in id order.
    def lock
      Integration.transaction do
        ids = scope.order(:id).lock.pluck(:id)
        @integration.reload
        yield [ @integration, *Integration.where(id: ids - [ @integration.id ]).order(:id) ]
      end
    end

    # A new authorization replaced the installation's tokens: every connection
    # takes the integration's.
    def replace!
      lock { |connections| store!(connections, @integration.credentials_data) }
    end

    # The grant Linear issued last, the only one it still honours. Its tokens all
    # last as long, so it is the one that expires last; the integration's own
    # wins a tie.
    def current(connections)
      connections.max_by { |connection| [ expiry(connection.credentials_data), connection == @integration ? 1 : 0 ] }
                 .credentials_data
    end

    # Writes the grant to every connection that holds another one, and brings
    # back the ones that were in error for want of it. Columns only: a
    # connection's own validations must not undo a rotation Linear has made.
    def store!(connections, grant)
      connections.each do |connection|
        changes = restored(connection)
        unless connection.credentials_data == grant
          connection.credentials_data = grant
          changes[:credentials] = connection.credentials
        end
        connection.update_columns(changes.merge(updated_at: Time.current)) if changes.any?
      end
    end

    # Linear refused the grant: the connections that hold it need a new authorization.
    def refused!(connections, grant, error)
      connections.select { |connection| connection.credentials_data["refresh_token"] == grant["refresh_token"] }.each do |connection|
        Rails.logger.warn("[Linear::Credential] integration #{connection.id} not authorized: #{error.message}")
        connection.update_columns(status: "error", settings: connection.settings.to_h.merge("error" => Credential::REAUTHORIZE),
                                  updated_at: Time.current)
      end
    end

    private

    def scope
      settings = @integration.settings.to_h
      organization = settings["organization_id"].presence
      actor = settings.dig("tracker_identity", "id").presence
      own = Integration.where(id: @integration.id)
      return own unless organization && actor

      own.or(Integration.where(provider: "linear").where("settings ->> 'auth_mode' = 'oauth'")
                        .where("settings ->> 'organization_id' = ?", organization)
                        .where("settings -> 'tracker_identity' ->> 'id' = ?", actor))
    end

    def expiry(grant)
      grant["expires_at"].present? ? Time.zone.parse(grant["expires_at"]).to_i : 0
    end

    def restored(connection)
      settings = connection.settings.to_h
      return {} unless connection.status.to_s == "error" && settings["error"] == Credential::REAUTHORIZE

      { status: Array(settings["linear_teams"]).any? ? "active" : "inactive", settings: settings.except("error") }
    end
  end
end
