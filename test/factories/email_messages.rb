# frozen_string_literal: true

FactoryBot.define do
  factory :email_message do
    email_inbox
    direction { "in" }
    sequence(:message_id) { |n| "message-#{n}@example.com" }
    thread_key { message_id }
    from_address { "ada@example.com" }
    to_addresses { [ email_inbox.address ] }
    subject { "Review the deck" }
    text { "Please review the attached deck." }
    authenticated { true }
    status { "accepted" }
  end
end
