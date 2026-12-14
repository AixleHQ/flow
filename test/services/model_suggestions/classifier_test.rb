# frozen_string_literal: true

require "test_helper"

# Contract test of the Jev decision API as the client uses it, and of the shape FakeModelClassifier returns.
module ModelSuggestions
  class ClassifierTest < ActiveSupport::TestCase
    URL = "https://api.typesafe.ai/v1/systemone"

    setup { @client = Classifier.new(api_key: "jev-key", retry_interval: 0) }

    def answers(difficulty: 1.7, needs: {})
      kinds = Kinds::ALL.to_h { |kind| [ "needs__#{kind.id}", { "noul" => needs.fetch(kind.id, 0.1) } ] }
      { answers: kinds.merge("difficulty" => { "score" => difficulty, "confidence" => 0.3,
                                               "probabilities" => { "0" => 0.1, "1" => 0.3, "2" => 0.6 } }),
        model: "jev-1.14.0", usage: { input_tokens: 3500, output_tokens: 400 } }
    end

    test "asks the difficulty and every kind of work about the step text and reads the answers" do
      stub = stub_request(:post, URL)
             .with(headers: { "Authorization" => "Bearer jev-key", "Content-Type" => "application/json" }) do |request|
               body = JSON.parse(request.body)
               body["model"] == "jev-latest" && body["state"] == "# Workflow: Release" &&
                 body["questions"].keys.sort == (Kinds::ALL.map { |k| "needs__#{k.id}" } + [ "difficulty" ]).sort &&
                 body.dig("questions", "difficulty", "criteria").first.start_with?("simple: Routine") &&
                 body.dig("questions", "needs__docs", "type") == "noul"
             end
             .to_return(status: 200, body: answers(needs: { "code_write" => 0.9, "autonomy" => 0.8 }).to_json)

      rating = @client.rate("# Workflow: Release")

      assert_requested stub
      assert_in_delta 1.7, rating.difficulty
      assert_in_delta 0.9, rating.need("code_write")
      assert_equal "hard", rating.rung
      assert_equal Kinds::ALL.map(&:id).sort, rating.needs.keys.sort
      assert_equal rating.class, FakeModelClassifier.new.rate("anything").class
    end

    test "a server error is retried, then raises" do
      stub = stub_request(:post, URL).to_return(status: 503)

      error = assert_raises(Classifier::Error) { @client.rate("text") }

      assert_requested stub, times: 3
      assert_match(/answered 503/, error.message)
    end

    test "a rate limit followed by an answer succeeds" do
      stub_request(:post, URL).to_return({ status: 429 }, { status: 200, body: answers(difficulty: 0.4).to_json })

      assert_equal "simple", @client.rate("text").rung
    end

    test "an answer without a difficulty is a failure, not a simple step" do
      stub_request(:post, URL).to_return(status: 200, body: { answers: { "difficulty" => { "type" => "refusal" } } }.to_json)

      assert_raises(Classifier::Error) { @client.rate("text") }
    end

    test "a connection that cannot open raises the client's error" do
      stub_request(:post, URL).to_raise(Faraday::ConnectionFailed.new("refused"))

      error = assert_raises(Classifier::Error) { @client.rate("text") }
      assert_match(/did not answer/, error.message)
    end
  end
end
