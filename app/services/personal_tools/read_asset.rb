# frozen_string_literal: true

module PersonalTools
  # Reads a file the platform holds: a workflow run's output, a file attached
  # to a board task, or a project asset. The run and task views list these
  # files by id; this is how a caller gets at them without the REST API.
  class ReadAsset < Base
    SOURCES = %w[run task project].freeze
    DEFAULT_LIMIT = 50_000
    MAX_LIMIT = 200_000
    DOWNLOAD_EXPIRES_IN = 15.minutes
    TEXT_TYPES = %r{\A(text/|application/(json|x?yaml|xml|javascript|x-sh|x-ndjson|sql|toml))}

    tool do
      display_name "Read Asset"
      description "Read a file the platform holds: an output a workflow run wrote to /workspace/outputs " \
                  "(source \"run\", with run_id; get_workflow_run lists them), a file attached to a board task " \
                  "(source \"task\", with task_number or task_id; get_board_task lists them), or a project " \
                  "asset (source \"project\"; list_assets lists them). Returns up to `limit` bytes of text from " \
                  "`offset`; follow next_offset to page through a large file. A binary file (an Excel workbook, " \
                  "a PDF, an image) comes back with binary: true and no content. Every answer carries a " \
                  "download_url valid for #{DOWNLOAD_EXPIRES_IN.in_minutes.to_i} minutes: fetch the whole file " \
                  "with `curl -sS -o <name> '<download_url>'` and open it locally."
      audience :user
      tags :resources
      read_only
      returns name: :string, content_type: :string?, size: :integer, download_url: :string,
              download_expires_in_seconds: :integer, binary: :boolean, offset: optional(:integer),
              next_offset: optional(:integer?), content: optional(:string)
      param :project_id, type: :integer, description: "Project id.", required: true
      param :source, type: :string, enum: SOURCES, required: true,
                     description: "Where the file lives: run, task or project."
      param :asset_id, type: :integer, required: true,
                       description: "The file's id, as the run, task or asset listing shows it."
      param :run_id, type: :integer, description: "Workflow run id (source run)."
      param :task_number, type: :integer, description: "(source task) #{TASK_NUMBER_PARAM}"
      param :task_id, type: :integer, description: "(source task) #{TASK_ID_PARAM}"
      param :offset, type: :integer, description: "Byte offset to start reading at (default 0)."
      param :limit, type: :integer,
                    description: "Bytes to return (default #{DEFAULT_LIMIT}, at most #{MAX_LIMIT})."
    end

    def execute
      project = find_project!
      return error("source must be one of: #{SOURCES.join(', ')}") unless SOURCES.include?(params[:source])
      return error("run_id is required for source run") if params[:source] == "run" && params[:run_id].blank?
      if params[:source] == "task" && params[:task_id].blank? && params[:task_number].blank?
        return error("task_number or task_id is required for source task")
      end

      record = find_record(project)
      return error("#{params[:source].capitalize} file #{params[:asset_id]} not found") unless record

      file = file_of(record)
      return error("#{record.name} has no stored file") unless file

      read(record, file)
    end

    private

    def find_record(project)
      case params[:source]
      when "run"
        authorize!(project, :show?, policy: Web::Company::Projects::WorkflowRunsPolicy, project: project)
        WorkflowRun.where(project: project).find_by(id: params[:run_id])&.workflow_run_assets&.find_by(id: params[:asset_id])
      when "task"
        return nil unless project.board

        authorize!(project.board, :show?, policy: Web::Company::Projects::Board::TasksPolicy, project: project)
        find_task(project.board.board_tasks)&.task_assets&.find_by(id: params[:asset_id])
      when "project"
        authorize!(project, :index?, policy: Web::Company::Projects::AssetsPolicy, project: project)
        Asset.accessible_from_project(project).find_by(id: params[:asset_id])
      end
    end

    def file_of(record)
      record.is_a?(Asset) ? record.latest_version&.file : record.file
    end

    def read(record, file)
      size = file.size.to_i
      type = file.mime_type.to_s
      offset = [ params[:offset].to_i, 0 ].max
      limit = params[:limit].to_i.positive? ? [ params[:limit].to_i, MAX_LIMIT ].min : DEFAULT_LIMIT

      chunk = read_range(file, offset, limit)
      text = whole_characters(chunk)
      about = { name: record.name, content_type: type.presence, size: size,
                download_url: download_url(record, file), download_expires_in_seconds: DOWNLOAD_EXPIRES_IN.to_i }
      return success(about.merge(binary: true)) unless text?(type, text)

      next_offset = offset + text.bytesize
      success(about.merge(binary: false, offset: offset, next_offset: next_offset < size ? next_offset : nil,
                          content: text))
    end

    # On text answers too: text?'s guess misses text in other encodings (a
    # UTF-16 CSV reads as binary), and a large file is one download, not many pages.
    # The storage key carries no file name, so the download is told to keep it.
    def download_url(record, file)
      file.url(expires_in: DOWNLOAD_EXPIRES_IN.to_i,
               response_content_disposition: ContentDisposition.attachment(record.name))
    end

    # Seek when the storage IO allows it, so a large output is not pulled whole
    # for one page; otherwise read and slice.
    def read_range(file, offset, limit)
      file.open do |io|
        io.seek(offset) if offset.positive?
        io.read(limit).to_s
      end
    rescue StandardError
      file.read.to_s.byteslice(offset, limit).to_s
    end

    # A page boundary can split a multi-byte character; hand back only whole
    # ones and let next_offset resume at the cut.
    def whole_characters(chunk)
      text = chunk.dup.force_encoding(Encoding::UTF_8)
      3.times do
        break if text.valid_encoding? || text.empty?

        text = text.byteslice(0, text.bytesize - 1)
      end
      text
    end

    def text?(type, text)
      return false unless text.valid_encoding?
      return true if type.match?(TEXT_TYPES)

      !text.include?("\u0000")
    end
  end
end
