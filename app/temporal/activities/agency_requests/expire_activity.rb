# frozen_string_literal: true

module Activities
  module AgencyRequests
    # Drops the agency proposals and requests nobody answered within
    # AgencyClientRequest::VALID_FOR (docs/design/agency-partners.md §5.2).
    class ExpireActivity < Base
      def run(_input = nil)
        expired = 0
        AgencyClientRequest.due_to_expire.find_each do |request|
          request.expire!
          expired += 1
        end
        log(:info, "Expired #{expired} agency requests")
        { expired_count: expired }
      end
    end
  end
end
