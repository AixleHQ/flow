# frozen_string_literal: true

FactoryBot.define do
  factory :operator_action do
    operator factory: %i[user super_admin]
    operator_email { operator&.email.to_s }
    endpoint { "admin/users#index" }
    http_method { "GET" }
    path { "/admin/users" }
    status { 200 }
  end
end
