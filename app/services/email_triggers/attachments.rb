# frozen_string_literal: true

module EmailTriggers
  # An email's files as the run's input assets, made once per message at fire
  # time: two triggers on one address share them, and an email no trigger took
  # leaves no assets behind. A file that fails is logged and skipped — a bad
  # attachment must not lose the trigger.
  module Attachments
    FOLDER = "email"
    MAX_FILES = 20

    module_function

    def ingest(message, project:, user:)
      return [] if message.nil? || project.nil? || message.attachments.none? { |file| !file["inline"] }

      message.with_lock do
        next owned(message, project) if message.asset_ids.present?

        ids = files(message).first(MAX_FILES).filter_map { |part| create_asset(part, project, user)&.id }
        message.update!(asset_ids: ids)
        ids
      end
    rescue RawStore::Error, ActiveRecord::RecordInvalid => e
      Rails.logger.warn("[EmailTriggers::Attachments] message #{message&.id}: #{e.message}")
      []
    end

    def files(message)
      ParsedEmail.parse(RawStore.read(message.raw_location)).files.map(&:part)
    end

    def owned(message, project)
      TenantScope.owned(Asset, project: project).where(id: message.asset_ids).pluck(:id)
    end

    def create_asset(part, project, user)
      filename = File.basename(part.filename.to_s.scrub(""))
      filename = "attachment#{File.extname(filename)}" unless SafeRelativePath.valid?(filename)
      body = part.body.decoded
      tmp = Tempfile.new([ "email-", File.extname(filename) ])
      tmp.binmode
      tmp.write(body)
      tmp.rewind
      tmp.define_singleton_method(:original_filename) { filename }

      asset = build_asset(filename, project, user)
      AssetVersion.create!(asset: asset, uploaded_by: user, source: :email, file: tmp, file_size: body.bytesize,
                           content_type: part.mime_type)
      asset
    rescue ActiveRecord::RecordInvalid => e
      Rails.logger.warn("[EmailTriggers::Attachments] #{filename}: #{e.message}")
      nil
    ensure
      tmp&.close!
    end

    # Asset names are unique per (scope, folder): two emails may carry a file of the same name.
    def build_asset(filename, project, user)
      Asset.create!(name: filename, folder: FOLDER, scope: project, created_by: user, status: "active")
    rescue ActiveRecord::RecordInvalid
      base = File.basename(filename, ".*")
      Asset.create!(name: "#{base}-#{SecureRandom.hex(3)}#{File.extname(filename)}", folder: FOLDER, scope: project,
                    created_by: user, status: "active")
    end
  end
end
