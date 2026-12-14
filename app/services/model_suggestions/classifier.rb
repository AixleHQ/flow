# frozen_string_literal: true

module ModelSuggestions
  # Rates one step's text with Jev (https://docs.typesafe.ai), a decision model that answers with
  # probabilities rather than text: a Score question for the difficulty and a yes/no question per
  # kind of work. The URL is the vendor's, never a user's, so this does not go through SafeHttp.
  class Classifier
    URL = "https://api.typesafe.ai/v1/systemone"
    MODEL = "jev-latest"
    TIMEOUT = 15

    class Error < StandardError; end

    def self.build = new(api_key: Settings.model_suggestions.jev_api_key)

    def initialize(api_key:, url: URL, retry_interval: 0.5)
      @api_key = api_key
      @url = url
      @retry_interval = retry_interval
    end

    # @return [Rating]
    def rate(text)
      response = connection.post(@url, { model: MODEL, state: text, questions: QUESTIONS }.to_json)
      raise Error, "the classifier answered #{response.status}" unless response.success?

      parse(JSON.parse(response.body))
    rescue Faraday::Error, JSON::ParserError => e
      raise Error, "the classifier did not answer (#{e.class.name.demodulize})"
    end

    QUESTIONS = Kinds::ALL.to_h { |kind|
      [ "needs__#{kind.id}", { type: "noul", instructions: "Does doing this workflow step well require this capability: #{kind.definition}" } ]
    }.merge(
      "difficulty" => { type: "score", instructions: "How hard is this workflow step for an AI agent to do well?",
                        criteria: Kinds::DIFFICULTY.map { |label, description| "#{label}: #{description}" } }
    ).freeze

    private

    def parse(body)
      answers = body["answers"] || {}
      difficulty = answers.dig("difficulty", "score")
      raise Error, "the classifier gave no difficulty" unless difficulty.is_a?(Numeric)

      needs = Kinds::ALL.to_h { |kind| [ kind.id, answers.dig("needs__#{kind.id}", "noul").to_f ] }
      Rating.new(difficulty: difficulty.to_f, needs: needs)
    end

    def connection
      Faraday.new(headers: { "Authorization" => "Bearer #{@api_key}", "Content-Type" => "application/json" },
                  request: { timeout: TIMEOUT, open_timeout: 5 }) do |f|
        # The questions read nothing and change nothing, so a POST is safe to repeat.
        f.request :retry, max: 2, interval: @retry_interval, backoff_factor: 2, max_interval: 5, methods: %i[post],
                          retry_statuses: [ 429, 500, 502, 503, 504 ],
                          exceptions: [ Faraday::ConnectionFailed, Faraday::RetriableResponse ]
        f.adapter Faraday.default_adapter
      end
    end
  end
end
