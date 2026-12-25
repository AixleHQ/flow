# frozen_string_literal: true

module Github
  # Proves that the person connecting a GitHub App installation can see it,
  # through GitHub's user-to-server OAuth: their `code` is exchanged for their
  # token, and `GET /user/installations` has to list the installation.
  #
  # GitHub puts a code on the setup redirect only for a new installation with
  # "Request user authorization (OAuth) during installation" on. An update of an
  # installation that already exists (Configure → Save on GitHub) never carries
  # one, so GithubSetupController sends a person who arrives without a code
  # through .authorize_url, which comes back with one.
  #
  # A member who is not an organization owner never gets back from GitHub with
  # an installation id: GitHub only lets them request the App, and once it is
  # installed its Configure page has nothing for them to save. They link it
  # through .authorize_url alone, choosing among #installations.
  #
  # Enforced once the deployment sets GITHUB_APP_VERIFY_INSTALLATION_OWNER and configures
  # the App's client id and secret. The client credentials alone only enable
  # connecting a user's own account.
  # Without them the one-installation-per-company claim on Integration is the
  # only guard, and an installation nobody has connected yet can be connected
  # by whoever forges the setup callback first.
  class InstallationOwnership
    AUTHORIZE_URL = "https://github.com/login/oauth/authorize"
    # One installation token can be narrowed to at most this many repositories, so of a
    # longer list only the length is kept.
    MAX_LISTED = 500
    PAGE = 100

    def self.enforced?
      Settings.github.verify_installation_owner == true && Settings.github.client_id.present? && Settings.github.client_secret.present?
    end

    # `redirect_uri` has to be one of the App's registered Redirect URIs.
    def self.authorize_url(redirect_uri:, state:)
      "#{AUTHORIZE_URL}?#{URI.encode_www_form(client_id: Settings.github.client_id, redirect_uri: redirect_uri, state: state)}"
    end

    class Error < StandardError; end

    # `installations` stands in for a code when they were listed for this person
    # moments ago (Github::InstallationChoices).
    def initialize(code: nil, installations: nil)
      @code = code.to_s
      @installations = installations
    end

    def includes?(installation_id)
      installations.any? { |installation| installation["id"] == installation_id.to_i }
    rescue Error
      false
    end

    # The App's installations the person can see, as
    # { "id", "account_login", "account_type", "repository_selection" }.
    # The code is single-use, so the list is fetched once per instance.
    def installations
      @installations ||= fetch_installations
    end

    # What the person can push to in one installation: { "total" => n, "repositories" =>
    # [ { "id", "name" } ] }, the list nil past MAX_LISTED. Seeing an installation, or
    # reading its repositories, is not enough: the connection writes with the App's own
    # permissions, and every member of an organization may read all of it by default.
    def reach(installation_id)
      listed = installations.find { |installation| installation["id"] == installation_id.to_i }
      return listed["reach"] || raise(Error, "unlisted") if listed&.key?("reach")

      fetch_reach(installation_id.to_i)
    end

    # #installations, each with its #reach, for a list kept after the code is spent
    # (Github::InstallationChoices). One that GitHub would not list is kept without it,
    # and refused only if it is the one picked.
    def installations_with_reach
      installations.map do |installation|
        installation.merge("reach" => reach(installation["id"]))
      rescue Error
        installation.merge("reach" => nil)
      end
    end

    private

    # The code is spent by the first request that reaches GitHub, so it keeps its own
    # timeout while the request has any time left (Http::Deadline::Middleware, `whole`).
    def web_flow_client
      stack = Octokit::Default.middleware.dup.tap { |builder| builder.use Http::Deadline::Middleware, whole: true }
      Octokit::Client.new(middleware: stack)
    end

    def access_token
      @access_token ||= begin
        raise Error, "no code" if @code.blank?

        token = web_flow_client.exchange_code_for_token(@code, Settings.github.client_id, Settings.github.client_secret)
        value = token.respond_to?(:access_token) ? token.access_token : token[:access_token]
        raise Error, "GitHub returned no token for the code" if value.blank?

        value
      end
    rescue Octokit::Error, Faraday::Error => e
      Rails.logger.warn("[Github::InstallationOwnership] verification failed: #{e.class}")
      raise Error, e.class.name
    end

    def user_client = @user_client ||= Octokit::Client.new(access_token: access_token)

    def fetch_reach(installation_id)
      writable = []
      page = 1
      loop do
        listed = user_client.find_installation_repositories_for_user(installation_id, per_page: PAGE, page: page)
        rows = Array(listed[:repositories])
        pushable = rows.select { |repository| repository.dig(:permissions, :push) == true }
        writable.concat(pushable)
        # Past the limit only all of the installation can be linked, and this is not all of it.
        break if writable.size > MAX_LISTED && pushable.size < rows.size
        break if rows.empty? || page * PAGE >= listed[:total_count].to_i

        page += 1
      end
      { "total" => writable.size,
        "repositories" => (writable.map { |repository| { "id" => repository[:id].to_i, "name" => repository[:name].to_s } } if writable.size <= MAX_LISTED) }
    rescue Octokit::Error, Faraday::Error => e
      Rails.logger.warn("[Github::InstallationOwnership] listing repositories failed: #{e.class}")
      raise Error, e.class.name
    end

    def fetch_installations
      response = user_client.find_user_installations(per_page: 100)
      Array(response[:installations]).map do |installation|
        { "id" => installation[:id].to_i, "account_login" => installation.dig(:account, :login).to_s,
          "account_type" => installation.dig(:account, :type).to_s,
          "repository_selection" => installation[:repository_selection].to_s }
      end
    rescue Octokit::Error, Faraday::Error => e
      Rails.logger.warn("[Github::InstallationOwnership] verification failed: #{e.class}")
      raise Error, e.class.name
    end
  end
end
