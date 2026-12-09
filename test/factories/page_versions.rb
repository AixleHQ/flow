# frozen_string_literal: true

FactoryBot.define do
  factory :page_version do
    page
    sequence(:number) { |n| n }
    manifest { [ { "path" => "index.html", "size" => 12, "content_type" => "text/html" } ] }
    source { "publish" }
  end
end
