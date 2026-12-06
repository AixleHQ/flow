# frozen_string_literal: true

module Activities
  module Pages
    class SweepActivity < ::Activities::Base
      def run(_input = nil)
        ::Pages::Sweep.call
      end
    end
  end
end
