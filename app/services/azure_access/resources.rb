# frozen_string_literal: true

module AzureAccess
  # The resource an access token is for: a short name a step types, or the resource's own URI.
  # Entra issues one token per resource and takes it as the `<uri>/.default` scope.
  module Resources
    ALIASES = {
      "arm" => "https://management.azure.com",
      "graph" => "https://graph.microsoft.com",
      "storage" => "https://storage.azure.com",
      "keyvault" => "https://vault.azure.net"
    }.freeze
    DEFAULT = "arm"
    URI_FORMAT = %r{\A(https|api)://[A-Za-z0-9.\-_/:]+\z}

    module_function

    def resolve(name)
      name = name.to_s.strip.presence || DEFAULT
      uri = ALIASES.fetch(name.downcase, name).delete_suffix("/.default").delete_suffix("/")
      raise ResourceError, "#{name.inspect} is not an Azure resource: use #{ALIASES.keys.join(', ')} or a URI" \
        unless uri.match?(URI_FORMAT)

      uri
    end

    def scope(uri)
      "#{uri}/.default"
    end
  end
end
