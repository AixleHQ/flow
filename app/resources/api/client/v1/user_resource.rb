# frozen_string_literal: true

module Api
  module Client
    module V1
      class UserResource < Api::Client::ApplicationResource
        attributes :id, :name, :email
      end
    end
  end
end
