# frozen_string_literal: true

module Sessions
  # Moves one file a session left in /workspace/outputs into an uploader's cache storage.
  #
  # The container PUTs the file itself, over Uploads::ContainerTransfer's URL. Read through
  # this process instead, a file is held in memory twice (the tar stream and the entry in
  # it), and an archive of several hundred megabytes gets the whole Temporal worker killed
  # along with every other activity on it.
  class OutputUpload
    MAX_BYTES = 1.gigabyte
    # What this process still reads itself when the container could not upload.
    READ_MAX_BYTES = 50.megabytes
    TIMEOUT = 10.minutes.to_i

    # `file` is the cached Shrine::UploadedFile, nil when there is nothing to keep; `note`
    # says why an output was not collected, nil for one that was, or that is empty.
    Result = Data.define(:file, :note) do
      def initialize(file: nil, note: nil) = super
    end

    def initialize(session:, container:, runtime:, uploader:)
      @session = session
      @container = container
      @runtime = runtime
      @uploader = uploader
    end

    def call(path)
      size = size_of(path)
      return Result.new(note: "#{path} — could not be read") if size.nil?
      if size.zero?
        Rails.logger.info("[OutputUpload] session=#{@session.id} skipped #{path}: empty")
        return Result.new
      end
      return Result.new(note: "#{path} — #{human(size)}, over the #{human(MAX_BYTES)} an output may hold") if size > MAX_BYTES

      file = upload(path, size)
      return Result.new(file: file) if file
      return Result.new(note: "#{path} — #{human(size)}, could not be uploaded from the container") if size > READ_MAX_BYTES

      read(path)
    end

    private

    def size_of(path)
      stdout, _stderr, status = @runtime.exec(@container, [ "/bin/sh", "-c", "stat -c %s #{Shellwords.escape(path)}" ],
                                              stdout: true, stderr: true)
      Integer(Array(stdout).join.strip, 10, exception: false) if status.to_i.zero?
    end

    def upload(path, size)
      slot = Uploads::CacheUpload.mint(filename: path)
      url = Uploads::ContainerTransfer.put_url(@uploader, :cache, slot.id, expires_in: TIMEOUT + 60,
                                                                           host: @runtime.callback_url(:container_assets, @session))
      _stdout, stderr, status = @runtime.exec(@container, [ "/bin/sh", "-c", put_command(path, url) ],
                                              stdout: true, stderr: true, timeout: TIMEOUT + 60)
      unless status.to_i.zero? && @uploader.storages.fetch(:cache).exists?(slot.id)
        Rails.logger.warn("[OutputUpload] session=#{@session.id} #{path} was not uploaded from the container " \
                          "(exit #{status}): #{Array(stderr).join.strip.truncate(300)}")
        return nil
      end

      @uploader.uploaded_file(id: slot.id, storage: :cache, metadata: { "filename" => File.basename(path), "size" => size })
    rescue StandardError => e
      raise if Temporalio::Error.canceled?(e)

      Rails.logger.warn("[OutputUpload] session=#{@session.id} #{path} was not uploaded from the container: #{e.class}: #{e.message}")
      nil
    end

    # --globoff: curl expands [] and {} in the name given to -T as well as in the URL.
    def put_command(path, url)
      "curl -sS --globoff --noproxy '*' --fail --max-time #{TIMEOUT} -X PUT -T #{Shellwords.escape(path)} #{Shellwords.escape(url)}"
    end

    def read(path)
      result = @runtime.read_file_result(@container, path)
      return Result.new(note: "read_file #{path} — not collected whole: #{result.reason}") if result.content.blank? && !result.whole?
      return Result.new(note: "#{path} — could not be read") if result.content.blank?

      io = StringIO.new(result.content)
      io.define_singleton_method(:original_filename) { File.basename(path) }
      note = "read_file #{path} — not collected whole: #{result.reason}" unless result.whole?
      Result.new(file: @uploader.upload(io, :cache), note: note)
    end

    def human(bytes) = ActiveSupport::NumberHelper.number_to_human_size(bytes)
  end
end
