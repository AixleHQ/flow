# frozen_string_literal: true

require "test_helper"

class LegalDocumentTest < ActiveSupport::TestCase
  # The version each document is published at, and the SHA-256 of the text
  # published with it. Editing a document's view fails this test until somebody
  # decides what the edit is (see the failure message), so a new text cannot
  # ship under the version people already accepted.
  PUBLISHED = {
    "terms_of_service" => [ "2026-12-07", "c7334e2e3af38756b5ae0e2b353533556d28b72554930db00149a4b7b7b5e128" ],
    "terms_of_use" => [ "2026-12-07", "cdddc3615fb50d867251100f2cdf0b58662a2a14842f3b9d5292a5bebdb91022" ],
    "privacy_policy" => [ "2026-12-07", "b5e5e47fbe2bb767fae24271e5d3e43484aad40a05c349f7d80b2cd67e7b4baf" ],
    "subprocessors" => [ "2026-12-07", "dfa0d9064040feb6d36e0e29a6943aebf1ea45600f4d42bed8e8d1107160bcd0" ]
  }.freeze

  test "every document's text is published under the version recorded for it" do
    assert_equal PUBLISHED.keys.sort, LegalDocument::ALL.map(&:key).sort

    LegalDocument::ALL.each do |document|
      view = "app/views/web/legal/#{document.key}.html.erb"
      digest = Digest::SHA256.file(Rails.root.join(view)).hexdigest

      assert_equal PUBLISHED[document.key], [ document.version, digest ], <<~MESSAGE
        The #{document.title} (#{view}) is not the text recorded for its version.
        If the change is to what the document says, set its version in LegalDocument::ALL
        to the date it is published: everyone who accepts it is asked to accept again.
        If it is not (a typo, markup), keep the version.
        Either way, record the version and the new digest in #{self.class.name}::PUBLISHED:
          #{document.key}: #{digest}
      MESSAGE
    end
  end

  test "a document counts as recently updated for the notice period after its version date" do
    policy = LegalDocument::PRIVACY_POLICY

    travel_to(policy.updated_on + LegalDocument::CHANGE_NOTICE_PERIOD - 1.day) { assert policy.recently_updated? }
    travel_to(policy.updated_on + LegalDocument::CHANGE_NOTICE_PERIOD) { assert_not policy.recently_updated? }
  end

  test "the subprocessors list is a notice nobody is asked to accept" do
    assert_not_includes LegalDocument.accepted, LegalDocument::SUBPROCESSORS
    assert_not_includes LegalDocument.fingerprint, "subprocessors"
  end
end
