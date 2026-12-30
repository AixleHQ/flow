# frozen_string_literal: true

require "test_helper"

module Sessions
  class OutputUploadTest < ActiveSupport::TestCase
    include ContainerUploadHelper

    PATH = "/workspace/outputs/run [1].tar.gz"

    setup do
      @runtime = ContainerRuntime::FakeRuntime.new(filesystem: { PATH => "archive bytes" })
      @session = create(:terminal_session, user: create(:user, :with_company))
    end

    def upload(path = PATH)
      OutputUpload.new(session: @session, container: "c1", runtime: @runtime, uploader: WorkflowRunAssetUploader).call(path)
    end

    test "has the container put the file into the cache itself" do
      receive_container_uploads(@runtime)
      @runtime.expects(:read_file_result).never

      result = upload

      assert_nil result.note
      assert_equal "archive bytes", result.file.read
      assert_equal [ :cache, "run [1].tar.gz", 13 ], [ result.file.storage_key, result.file.original_filename, result.file.size ]
    end

    # curl expands [1] in the name given to -T, and the runtime gives an exec 30 seconds by default.
    test "the upload takes a name with brackets literally and has longer than an ordinary exec" do
      receive_container_uploads(@runtime)

      upload

      index = @runtime.execs.index { |cmd| cmd.join(" ").include?("curl") }
      assert_includes @runtime.execs[index].join(" "), "--globoff"
      assert_operator @runtime.exec_options[index][:timeout], :>, OutputUpload::TIMEOUT
    end

    test "reads a small file itself when the container could not upload it" do
      @runtime.fail_exec("curl", stderr: "curl: not found", exit_code: 127)

      result = upload

      assert_nil result.note
      assert_equal "archive bytes", result.file.read
    end

    test "never reads a large file itself" do
      @runtime.answer_exec("stat -c %s", stdout: (OutputUpload::READ_MAX_BYTES + 1).to_s)
      @runtime.fail_exec("curl")
      @runtime.expects(:read_file_result).never

      result = upload

      assert_nil result.file
      assert_match(/could not be uploaded from the container/, result.note)
    end

    test "refuses a file over the size an output may hold without moving it" do
      @runtime.answer_exec("stat -c %s", stdout: (OutputUpload::MAX_BYTES + 1).to_s)

      result = upload

      assert_nil result.file
      assert_match(/over the 1 GB an output may hold/, result.note)
      assert_empty @runtime.uploads
    end

    test "says so when the file cannot be read, and nothing of an empty one" do
      @runtime.fs["/workspace/outputs/empty"] = ""

      assert_match(/could not be read/, upload("/workspace/outputs/gone").note)
      assert_equal OutputUpload::Result.new, upload("/workspace/outputs/empty")
    end
  end
end
