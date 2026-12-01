# frozen_string_literal: true

module EmailTriggers
  # Where a raw message lives: the bucket SES wrote it to, or the app's own
  # storage for a message the raw ingress received. A location is a plain hash
  # stored on the EmailMessage, so the retention sweep can remove what is ours.
  module RawStore
    class Error < StandardError; end

    SHRINE_PREFIX = "email/raw"

    module_function

    def store(raw)
      key = "#{SHRINE_PREFIX}/#{Time.current.utc.strftime('%Y/%m/%d')}/#{SecureRandom.uuid}.eml"
      ::Shrine.storages[:store].upload(StringIO.new(raw.to_s.b), key)
      { "storage" => "shrine", "key" => key }
    end

    def read(location)
      location = location.to_h.stringify_keys
      case location["storage"]
      when "shrine" then ::Shrine.storages[:store].open(location["key"]).read
      when "s3" then read_s3(location)
      else raise Error, "no raw message stored"
      end
    rescue ::Aws::S3::Errors::ServiceError, ::Shrine::FileNotFound => e
      raise Error, "#{e.class.name.demodulize}: #{e.message}"
    end

    def delete(location)
      location = location.to_h.stringify_keys
      ::Shrine.storages[:store].delete(location["key"]) if location["storage"] == "shrine" && location["key"].present?
    end

    def read_s3(location)
      raise Error, "the message is not in the inbound bucket" unless location["bucket"] == Config.bucket

      s3_client.get_object(bucket: location["bucket"], key: location["key"]).body.read
    end

    def s3_client
      ::Aws::S3::Client.new(region: Config.region)
    end
  end
end
