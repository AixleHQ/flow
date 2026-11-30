# frozen_string_literal: true

class RepositoryService
  # The code host answered and refused the connection; the message is shown to the person
  # picking the repository, so it carries the host's own reason.
  class AccessRefused < StandardError; end

  def self.for(integration)
    case integration.provider.to_sym
    when :github then Github::RepositoryService.new(integration)
    when :gitlab then Gitlab::RepositoryService.new(integration)
    when :azure_devops then AzureDevops::RepositoryService.new(integration)
    when :bitbucket then Bitbucket::RepositoryService.new(integration)
    else raise "Unsupported provider: #{integration.provider}"
    end
  end
end
