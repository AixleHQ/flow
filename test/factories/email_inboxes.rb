# frozen_string_literal: true

FactoryBot.define do
  factory :email_inbox do
    project
    address_prefix { "intake" }
  end
end
