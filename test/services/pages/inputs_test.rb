# frozen_string_literal: true

require "test_helper"

module Pages
  class InputsTest < ActiveSupport::TestCase
    setup do
      @project = create(:project, :standalone)
      @session = create(:terminal_session, :agent_session, user: @project.owner, project: @project)
      @read = create(:page, project: @project)
      @edit = create(:page, project: @project)
    end

    test "only live pages of the session's own project are attached, each read or edit" do
      paused = create(:page, :paused, project: @project)
      foreign = create(:page)

      Inputs.attach!(@session, { @read.id => "read", @edit.id.to_s => "edit", paused.id => "edit", foreign.id => "edit" })

      assert_equal({ @read.id => "read", @edit.id => "edit" }, @session.session_pages.pluck(:page_id, :access).to_h)
      assert Inputs.editable?(@session, @edit)
      assert_not Inputs.editable?(@session, @read)
      assert Inputs.readable?(@session, @read)
      assert_not Inputs.readable?(@session, foreign)
    end

    test "attaching again replaces the set, and an unknown access reads as read" do
      Inputs.attach!(@session, { @read.id => "edit", @edit.id => "edit" })

      Inputs.attach!(@session, ActionController::Parameters.new(@read.id.to_s => "admin"))

      assert_equal({ @read.id => "read" }, @session.session_pages.pluck(:page_id, :access).to_h)
    end

    test "a page that stopped being live drops out of the session's inputs" do
      Inputs.attach!(@session, { @read.id => "read", @edit.id => "edit" })
      @edit.update!(taken_down_at: Time.current)

      assert_equal [ @read.id ], Inputs.for(@session.reload).map(&:page_id)
    end

    test "a session with no project gets nothing" do
      login = create(:terminal_session, :auth_setup, user: @project.owner)

      Inputs.attach!(login, { @read.id => "read" })

      assert_empty login.session_pages
    end
  end
end
