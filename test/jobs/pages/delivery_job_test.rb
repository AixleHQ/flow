# frozen_string_literal: true

require "test_helper"

module Pages
  class DeliveryJobTest < ActiveJob::TestCase
    setup do
      company = create(:company, interactive_pages_enabled: true)
      owner = create(:user, company: company)
      project = create(:project, company: company, owner: owner, interactive_pages_enabled: true)
      step = create(:step, workflow: create(:workflow, scope: project))
      starting = create(:terminal_session, :agent_session, :running, user: owner, project: project, mode: "interactive")
      @page = create(:page, project: project, owner: owner, chat_enabled: true, setup_step: step, current_session: starting)
      create(:page_message, page: @page)
    end

    test "while the agent is starting, the chain polls again with the next attempt" do
      assert_enqueued_with(job: DeliveryJob, args: [ "messages", @page.id, 4 ]) do
        DeliveryJob.perform_now("messages", @page.id, 3)
      end
    end

    test "the chain gives up after its last attempt" do
      assert_no_enqueued_jobs do
        DeliveryJob.perform_now("messages", @page.id, DeliveryJob::MAX_ATTEMPTS)
      end
    end

    test "a page or review that is gone ends the chain" do
      assert_no_enqueued_jobs do
        DeliveryJob.perform_now("messages", 0)
        DeliveryJob.perform_now("review", 0)
      end
    end

    test "an unknown kind is refused" do
      assert_raises(ArgumentError) { DeliveryJob.perform_now("pages", @page.id) }
    end

    test "kick starts a chain at its first attempt" do
      assert_enqueued_with(job: DeliveryJob, args: [ "review", 42, 0 ]) { DeliveryJob.kick("review", 42) }
    end
  end
end
