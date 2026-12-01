# frozen_string_literal: true

module Activities
  module EmailTriggers
    # Deletes the email journal past its retention, with the raw messages the
    # app stored itself; SES's bucket expires its own (docs/design/email-triggers.md §11).
    class SweepActivity < ::Activities::Base
      BATCH = 500

      def run(_input = nil)
        deleted = 0
        ::EmailMessage.expired.in_batches(of: BATCH) do |batch|
          batch.where("raw_location ->> 'storage' = 'shrine'").pluck(:raw_location).each do |location|
            ::EmailTriggers::RawStore.delete(location)
          end
          deleted += batch.delete_all
        end
        { deleted: deleted }
      end
    end
  end
end
