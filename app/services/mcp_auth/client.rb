# frozen_string_literal: true

module MCPAuth
  # The client asking for authorization, whichever way it identified itself.
  # `host` is set for a CIMD client only: the host its client_id URL is served
  # from, the one thing about it that is not self-asserted. `name` is whatever
  # the client calls itself, except for Aixle's own apps, whose names are ours.
  Client = Data.define(:client_id, :kind, :name, :host, :redirect_uris) do
    def self.resolve(client_id)
      raise InvalidClient, "The request names no client" if client_id.blank?

      first_party = FirstPartyClients.resolve(client_id)
      return first_party if first_party

      client = ClientMetadataDocument.url?(client_id) ? ClientMetadataDocument.fetch(client_id) : registered(client_id)
      if FirstPartyClients.name_taken?(client.name)
        raise InvalidClient, "This app calls itself by the name of one of Aixle's own apps"
      end

      client
    end

    def self.registered(client_id)
      record = MCPAuthClient.find_by(client_id: client_id.to_s)
      raise InvalidClient, "This app is not registered with Aixle" if record.nil?

      record.note_use!
      new(client_id: record.client_id, kind: "dcr", name: record.client_name, host: nil,
          redirect_uris: record.redirect_uris)
    end
    private_class_method :registered

    def first_party? = kind == "first_party"

    def label
      return name if first_party?
      return name.presence || "An unnamed app" if host.nil?

      name.present? ? "#{name} (#{host})" : host
    end
  end
end
