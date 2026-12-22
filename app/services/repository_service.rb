# frozen_string_literal: true

class RepositoryService
  # The code host answered and refused the connection; the message is shown to the person
  # picking the repository, so it carries the host's own reason.
  class AccessRefused < StandardError; end

  # The code host could not be asked just now (it is rate limiting, or did not answer).
  # The picker shows the message instead of an empty list of repositories or branches;
  # `partial` is what was read before it failed.
  class ListingFailed < StandardError
    attr_reader :partial

    def self.unavailable(host, rate_limited:, partial: [], listing: "repositories")
      reason = rate_limited ? "is rate limiting this connection" : "did not answer"
      outcome = partial.empty? ? "so no #{listing} could be listed" : "so the list is incomplete"
      new("#{host} #{reason}, #{outcome}. Try again in a minute.", partial: partial)
    end

    def initialize(message, partial: [])
      super(message)
      @partial = partial
    end
  end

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
