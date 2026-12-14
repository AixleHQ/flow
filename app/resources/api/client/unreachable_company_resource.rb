# frozen_string_literal: true

module Api
  module Client
    # A company the person belongs to that the sign-in leaves out: its sign-in
    # policy asks for a method the consenting session did not prove.
    class UnreachableCompanyResource < ApplicationResource
      attributes :id, :slug, :name

      attribute :reason do |_company|
        "sign_in_method"
      end
    end
  end
end
