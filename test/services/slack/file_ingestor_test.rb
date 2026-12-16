# frozen_string_literal: true

require "test_helper"

module Slack
  class FileIngestorTest < ActiveSupport::TestCase
    setup do
      @user = create(:user, :with_company)
      @project = create(:project, owner: @user, company: @user.companies.first)
      @integration = Integration.create!(
        provider: :slack, company: @user.companies.first, project: @project, connected_by: @user,
        name: "Acme", status: :active
      )
      @integration.update!(credentials_data: { "bot_token" => "xoxb-1", "team_id" => "T1" })
      stub_slack_client!
    end

    def ingestor
      Slack::FileIngestor.new(integration: @integration, project: @project)
    end

    def file(id: "F1", name: "spec.pdf", size: 100, url: "https://files.slack.com/x")
      { "id" => id, "name" => name, "size" => size, "url_private" => url, "mimetype" => "application/pdf" }
    end

    test "downloads a file with the bot token and stores it as a project asset" do
      fake_slack.file_body = "PDFBYTES"

      ids = nil
      assert_difference -> { Asset.count } => 1, -> { AssetVersion.count } => 1 do
        ids = ingestor.ingest([ file ])
      end

      asset = Asset.find(ids.first)
      assert_equal "Project", asset.scope_type
      assert_equal @project.id, asset.scope_id
      assert_equal @user, asset.created_by
      assert_equal "spec.pdf", asset.name
      assert asset.versions.first.slack?
      assert_equal "xoxb-1", fake_slack.last_download[:token]
    end

    test "skips files over the size cap without downloading" do
      assert_no_difference -> { Asset.count } do
        assert_equal [], ingestor.ingest([ file(size: 60 * 1024 * 1024) ])
      end
      assert_equal [], fake_slack.downloads
    end

    test "skips a file whose download fails and keeps the rest" do
      # Per-file error injection (first download raises, second succeeds) — a
      # sequence the canonical fake cannot express, so we drive it through the
      # fake's own download_file while still routing Slack::Client via the seam.
      fake_slack.stubs(:download_file).raises(Slack::Client::Error.new("file_not_found")).then.returns("OK")

      ids = ingestor.ingest([ file(id: "F1", name: "bad.txt"), file(id: "F2", name: "good.txt") ])
      assert_equal 1, ids.size
    end

    test "one file Slack does not deliver is left out and the next ones are still read" do
      fake_slack.stubs(:download_file).raises(Slack::Client::Unreachable).then.returns("OK")

      ids = ingestor.ingest([ file(id: "F1", name: "a.txt"), file(id: "F2", name: "b.txt"), file(id: "F3", name: "c.txt") ])

      assert_equal %w[b.txt c.txt], Asset.where(id: ids).order(:id).pluck(:name)
    end

    test "two undelivered files in a row end the batch and the files already read are kept" do
      gone = Slack::Client::Unreachable
      fake_slack.stubs(:download_file).returns("OK").then.raises(gone).then.raises(gone).then.returns("LATE")

      ids = ingestor.ingest(%w[a b c d].map { |name| file(id: name, name: "#{name}.txt") })

      assert_equal %w[a.txt], Asset.where(id: ids).pluck(:name)
    end

    test "a file that is skipped without a download does not hide that Slack delivers nothing" do
      gone = Slack::Client::Unreachable
      fake_slack.stubs(:download_file).raises(gone).then.raises(gone).then.returns("LATE")
      too_big = file(id: "F2", size: 60 * 1024 * 1024)

      assert_empty ingestor.ingest([ file(id: "F1"), too_big, file(id: "F3"), file(id: "F4") ])
    end

    test "keeps only the last segment of a file name that carries a path" do
      fake_slack.file_body = "BYTES"

      names = [ "../../root/.bashrc", "dir/notes.txt", "..", "/" ].map do |name|
        Asset.find(ingestor.ingest([ file(id: SecureRandom.hex(2), name: name) ]).first).name
      end

      assert_equal ".bashrc", names[0]
      assert_equal "notes.txt", names[1]
      assert_match(/\Aslack-file/, names[2])
      assert_match(/\Aslack-file/, names[3])
    end

    test "disambiguates a clashing asset name across messages" do
      fake_slack.file_body = "BYTES"

      first = ingestor.ingest([ file(id: "F1", name: "dup.txt") ])
      second = ingestor.ingest([ file(id: "F2", name: "dup.txt") ])

      assert_not_equal first.first, second.first
      assert_equal 2, Asset.where(folder: "slack").count
    end

    test "skips a file whose URL is not a Slack host (SSRF guard)" do
      assert_equal [], ingestor.ingest([ file(url: "https://169.254.169.254/latest/meta-data") ])
      assert_equal [], fake_slack.downloads
    end

    test "returns [] when the install has no bot token" do
      @integration.update!(credentials_data: {})
      assert_equal [], ingestor.ingest([ file ])
      assert_equal [], fake_slack.downloads
    end
  end
end
