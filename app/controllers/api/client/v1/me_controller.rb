# frozen_string_literal: true

module Api
  module Client
    module V1
      class MeController < Api::Client::ApplicationController
        skip_before_action :refuse_grant_reaching_no_company

        # @summary Who the app is signed in as
        # @auth [client_bearer]
        # @response The person(200) [Hash{ data: Hash{ id: Integer, name: String, email: String } }]
        def show
          render json: { data: { id: current_user.id, name: current_user.name, email: current_user.email } }
        end
      end
    end
  end
end
