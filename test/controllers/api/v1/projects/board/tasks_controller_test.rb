# frozen_string_literal: true

require "test_helper"

module Api
  module V1
  module Projects
    module Board
      class TasksControllerTest < ActionController::TestCase
        setup do
          @company = create(:company)
          @user = create(:user, :onboarding_completed, company: @company)
          @project = create(:project, company: @company, owner: @user)
          @board = create(:board, project: @project)
          @col1 = create(:board_column, board: @board, name: "Todo")
          @col2 = create(:board_column, board: @board, name: "Done")
          @task = create(:board_task, board: @board, board_column: @col1)
          @workflow = create(:workflow, scope: @project)
          sign_in @user
        end

        test "index returns tasks json" do
          get :index, params: { project_id: @project.id }

          assert_response :success
        end

        test "index narrows to a board, or to the rest of the project for the search fall-through" do
          ops = create(:board, project: @project, name: "Ops", key: "OPS")
          triage = create(:board_column, board: ops, name: "Triage")
          on_ops = create(:board_task, board_column: triage, title: "Deploy fix")

          get :index, params: { project_id: @project.id, board: "ops" }
          assert_equal [ on_ops.id ], response.parsed_body.pluck("id")

          get :index, params: { project_id: @project.id, exclude_board: @board.key }
          assert_equal [ on_ops.id ], response.parsed_body.pluck("id")
        end

        test "index carries each card's budget rows without a query per card" do
          create(:task_budget, board_task: @task, runs_budget: 4, runs_spend: 3)

          get :index, params: { project_id: @project.id }

          row = response.parsed_body.first["taskBudgets"].sole
          assert_equal [ 4, 3 ], row.values_at("runsBudget", "runsSpend")

          create_list(:board_task, 3, board: @board, board_column: @col1)
          queries = []
          counter = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?("task_budget") }
          ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
            get :index, params: { project_id: @project.id }
          end
          assert_operator queries.size, :<=, 1
        end

        test "a task with no budget row has no budget rows" do
          get :index, params: { project_id: @project.id }

          assert_empty response.parsed_body.first["taskBudgets"]
        end

        test "index pages one column and reports its unpaginated total" do
          create_list(:board_task, 3, board: @board, board_column: @col1)
          create(:board_task, board: @board, board_column: @col2)

          get :index, params: { project_id: @project.id, board_column_id: @col1.id, limit: 2, offset: 0 }

          assert_response :success
          body = JSON.parse(response.body)
          assert_equal 2, body.length
          # @task plus the three above; the header is what lets the column header show a real total
          # while holding one page.
          assert_equal "4", response.headers["X-Total-Count"]
          assert(body.all? { |t| t["boardColumnId"] == @col1.id })
        end

        test "index pages in board order without repeating a task across pages" do
          tasks = 3.times.map { |i| create(:board_task, board: @board, board_column: @col2, position: i) }

          get :index, params: { project_id: @project.id, board_column_id: @col2.id, limit: 2, offset: 0 }
          first_page = JSON.parse(response.body).map { |t| t["id"] }
          get :index, params: { project_id: @project.id, board_column_id: @col2.id, limit: 2, offset: 2 }
          second_page = JSON.parse(response.body).map { |t| t["id"] }

          assert_equal tasks.map(&:id), first_page + second_page
        end

        test "index filters by the ransack predicates the board sends" do
          assignee = @user
          match = create(:board_task, board: @board, board_column: @col1, title: "Fix login crash",
            task_type: :bug, priority: :high, assignee: assignee)
          create(:board_task, board: @board, board_column: @col1, title: "Build settings page", task_type: :story)

          get :index, params: {
            project_id: @project.id,
            q: { title_i_cont: "login", task_type_eq: "bug", priority_eq: "high", assignee_id_eq: assignee.id }
          }

          assert_response :success
          assert_equal [ match.id ], JSON.parse(response.body).map { |t| t["id"] }
          assert_equal "1", response.headers["X-Total-Count"]
        end

        test "index search groups title and number under OR so a task number returns the matching task" do
          by_number = create(:board_task, board: @board, board_column: @col1, title: "Ship the release notes")
          # A task whose title contains the same digits as the searched number must still surface —
          # the grouping is an OR, not an AND.
          by_title = create(:board_task, board: @board, board_column: @col1, title: "Bug #{by_number.number} regression")

          get :index, params: {
            project_id: @project.id,
            q: { g: { "0" => { m: "or", title_i_cont: by_number.number.to_s, number_eq: by_number.number } } }
          }

          assert_response :success
          ids = JSON.parse(response.body).map { |t| t["id"] }
          assert_includes ids, by_number.id
          assert_includes ids, by_title.id
        end

        test "index exact number match is returned first when title also contains the same digits" do
          by_number = create(:board_task, board: @board, board_column: @col1, title: "Ship the release notes", position: 2)
          by_title = create(:board_task, board: @board, board_column: @col1, title: "Bug #{by_number.number} regression", position: 1)

          get :index, params: {
            project_id: @project.id,
            q: { g: { "0" => { m: "or", title_i_cont: by_number.number.to_s, number_eq: by_number.number } } }
          }

          assert_response :success
          ids = JSON.parse(response.body).map { |t| t["id"] }
          assert_equal by_number.id, ids.first, "exact number match must rank first regardless of board position"
          assert_includes ids, by_title.id
        end

        test "index number search matches the board-local number, not the global id" do
          other_board = create(:board, project: create(:project, company: @company, owner: @user))
          other_column = create(:board_column, board: other_board)
          create_list(:board_task, 3, board: other_board, board_column: other_column)
          second = create(:board_task, board: @board, board_column: @col1, title: "Second on this board")

          get :index, params: { project_id: @project.id, q: { g: { "0" => { m: "or", number_eq: 2 } } } }

          assert_response :success
          assert_equal [ second.id ], JSON.parse(response.body).map { |t| t["id"] }
        end

        # The OR combinator lives inside the search group, so it must not widen the sibling
        # assignee/type/priority filters — a search that matches by title but is owned by a
        # different assignee stays excluded when an assignee filter is applied.
        test "index search groups OR internally so sibling filters still AND" do
          mine = create(:board_task, board: @board, board_column: @col1, title: "Fix login crash", assignee: @user)
          other_user = create(:user, :onboarding_completed, company: @company)
          @project.add_collaborator(other_user)
          create(:board_task, board: @board, board_column: @col1, title: "Fix login timeout", assignee: other_user)

          get :index, params: {
            project_id: @project.id,
            q: { g: { "0" => { m: "or", title_i_cont: "login" } }, assignee_id_eq: @user.id }
          }

          assert_response :success
          assert_equal [ mine.id ], JSON.parse(response.body).map { |t| t["id"] }
        end

        test "index search by title alone (no id_eq) still narrows to the title match" do
          match = create(:board_task, board: @board, board_column: @col1, title: "Refactor billing")
          create(:board_task, board: @board, board_column: @col1, title: "Something else")

          get :index, params: {
            project_id: @project.id,
            q: { g: { "0" => { m: "or", title_i_cont: "billing" } } }
          }

          assert_response :success
          assert_equal [ match.id ], JSON.parse(response.body).map { |t| t["id"] }
        end

        test "index title search ignores case" do
          match = create(:board_task, board: @board, board_column: @col1, title: "Fix Login crash")
          create(:board_task, board: @board, board_column: @col1, title: "Something else")

          get :index, params: {
            project_id: @project.id,
            q: { g: { "0" => { m: "or", title_i_cont: "LOGIN" } } }
          }

          assert_response :success
          assert_equal [ match.id ], JSON.parse(response.body).map { |t| t["id"] }
        end

        test "index tags_match=all requires every tag, while the default still matches any" do
          both = create(:board_task, board: @board, board_column: @col1, tags: %w[api ui])
          one = create(:board_task, board: @board, board_column: @col1, tags: %w[api])

          get :index, params: { project_id: @project.id, tags: %w[api ui], tags_match: "all" }
          assert_equal [ both.id ], JSON.parse(response.body).map { |t| t["id"] }

          get :index, params: { project_id: @project.id, tags: %w[api ui] }
          assert_equal [ both.id, one.id ].sort, JSON.parse(response.body).map { |t| t["id"] }.sort
        end

        test "index archived=all returns active and archived tasks together" do
          archived = create(:board_task, board: @board, board_column: @col1, archived_at: Time.current)

          get :index, params: { project_id: @project.id, archived: "all" }

          ids = JSON.parse(response.body).map { |t| t["id"] }
          assert_includes ids, archived.id
          assert_includes ids, @task.id
          assert_equal "2", response.headers["X-Total-Count"]
        end

        test "show returns task json" do
          get :show, params: { project_id: @project.id, id: @task.id }

          assert_response :success
        end

        test "create returns task json" do
          post :create, params: {
            project_id: @project.id,
            board_task: { title: "New task", board_column_id: @col1.id }
          }

          assert_response :created
        end

        test "create attaches the new task to an epic" do
          epic = create(:board_task, board: @board, board_column: @col1, task_type: :epic)

          post :create, params: {
            project_id: @project.id,
            board_task: { title: "Child story", board_column_id: @col1.id, task_type: "story", parent_task_id: epic.id }
          }

          assert_response :created
          assert_equal epic.id, JSON.parse(response.body)["parentTaskId"]
          assert_equal epic.id, BoardTask.find_by(title: "Child story").parent_task_id
        end

        test "create with a non-epic parent returns unprocessable entity" do
          non_epic = create(:board_task, board: @board, board_column: @col1, task_type: :bug)

          post :create, params: {
            project_id: @project.id,
            board_task: { title: "Child story", board_column_id: @col1.id, parent_task_id: non_epic.id }
          }

          assert_response :unprocessable_entity
          assert_nil BoardTask.find_by(title: "Child story")
        end

        test "update returns task json" do
          patch :update, params: {
            project_id: @project.id,
            id: @task.id,
            board_task: { title: "Updated" }
          }

          assert_response :success
        end

        test "update assigns a valid epic parent" do
          epic = create(:board_task, board: @board, board_column: @col1, task_type: :epic)

          patch :update, params: {
            project_id: @project.id,
            id: @task.id,
            board_task: { parent_task_id: epic.id }
          }

          assert_response :success
          assert_equal epic.id, @task.reload.parent_task_id
        end

        test "update with invalid parent returns unprocessable entity instead of silently succeeding" do
          non_epic = create(:board_task, board: @board, board_column: @col1, task_type: :bug)

          patch :update, params: {
            project_id: @project.id,
            id: @task.id,
            board_task: { parent_task_id: non_epic.id }
          }

          assert_response :unprocessable_entity
          assert_nil @task.reload.parent_task_id
          assert JSON.parse(response.body)["message"].present?
        end

        test "destroy removes task" do
          delete :destroy, params: { project_id: @project.id, id: @task.id }

          assert_response :no_content
        end

        test "move returns task json" do
          patch :move, params: {
            project_id: @project.id,
            id: @task.id,
            column_id: @col2.id
          }

          assert_response :success
        end

        test "archive marks the task archived" do
          patch :archive, params: { project_id: @project.id, id: @task.id }

          assert_response :success
          assert_predicate @task.reload, :archived?
        end

        test "unarchive restores an archived task" do
          @task.update!(archived_at: Time.current)

          patch :unarchive, params: { project_id: @project.id, id: @task.id }

          assert_response :success
          assert_not @task.reload.archived?
        end

        test "index excludes archived tasks by default" do
          archived = create(:board_task, board: @board, board_column: @col1, archived_at: Time.current)

          get :index, params: { project_id: @project.id }

          assert_response :success
          ids = JSON.parse(response.body).map { |t| t["id"] }
          assert_includes ids, @task.id
          assert_not_includes ids, archived.id
        end

        test "index with archived filter returns only archived tasks" do
          archived = create(:board_task, board: @board, board_column: @col1, archived_at: Time.current)

          get :index, params: { project_id: @project.id, archived: "archived" }

          assert_response :success
          ids = JSON.parse(response.body).map { |t| t["id"] }
          assert_includes ids, archived.id
          assert_not_includes ids, @task.id
        end

        test "index supports limit and offset for on-demand loading" do
          create_list(:board_task, 3, board: @board, board_column: @col2)

          get :index, params: { project_id: @project.id, board_column_id: @col2.id, limit: 2, offset: 1 }

          assert_response :success
          assert_equal 2, JSON.parse(response.body).length
        end

        test "index answers at most 100 tasks, with or without a limit, and reports the whole count" do
          now = Time.current
          BoardTask.insert_all!((1..100).map do |n|
            { project_id: @project.id, board_column_id: @col2.id, title: "Task #{n}", number: 1000 + n, position: n,
              created_at: now, updated_at: now }
          end)

          get :index, params: { project_id: @project.id }
          assert_response :success
          assert_equal 100, JSON.parse(response.body).length
          assert_equal "101", response.headers["X-Total-Count"]

          get :index, params: { project_id: @project.id, limit: 5000 }
          assert_equal 100, JSON.parse(response.body).length

          get :index, params: { project_id: @project.id, limit: 100, offset: 100 }
          assert_equal 1, JSON.parse(response.body).length
        end

        test "index treats an unreadable limit or offset as absent instead of failing" do
          create_list(:board_task, 2, board: @board, board_column: @col2)

          [ { limit: "abc" }, { limit: "0" }, { limit: "-3" }, { limit: [ "1" ] }, { offset: "-5" }, { offset: "x" },
            { offset: (2**63).to_s } ].each do |bad|
            get :index, params: { project_id: @project.id, board_column_id: @col2.id }.merge(bad)

            assert_response :success, bad.inspect
            assert_equal 2, JSON.parse(response.body).length, bad.inspect
          end
        end

        test "index takes the Tasks list's saved-view filters and lists the latest change first" do
          @project.board_fields.create!(label: "Release notes", field_type: "text")
          ops = create(:board, project: @project, name: "Ops", key: "OPS")
          icebox = create(:board_column, project: @project, name: "Icebox")
          older = create(:board_task, board_column: icebox, title: "Older", field_values: { "release_notes" => "beta flag" })
          newer = create(:board_task, board_column: create(:board_column, board: ops), title: "Newer",
                                      field_values: { "release_notes" => "beta build" })
          create(:board_task, board_column: icebox, title: "No notes")
          older.update!(updated_at: 2.days.ago)

          get :index, params: { project_id: @project.id, board_ids: [ ops.id.to_s ], no_board: "true",
                                fields: { release_notes: { contains: "beta" } }, sort: "updated",
                                view: "card", limit: 1, offset: 0 }

          assert_response :success
          assert_equal [ newer.id ], response.parsed_body.pluck("id")
          assert_equal "2", response.headers["X-Total-Count"]

          get :index, params: { project_id: @project.id, board_ids: [ ops.id.to_s ], no_board: "true",
                                fields: { release_notes: { contains: "beta" } }, sort: "updated", limit: 1, offset: 1 }

          assert_equal [ older.id ], response.parsed_body.pluck("id")
        end

        test "index ignores a q that is a plain string instead of failing" do
          get :index, params: { project_id: @project.id, q: "foo" }

          assert_response :success
          assert_includes JSON.parse(response.body).map { |t| t["id"] }, @task.id
          assert_equal "1", response.headers["X-Total-Count"]
        end

        test "index ignores a q that is an array" do
          get :index, params: { project_id: @project.id, q: [ "foo" ] }

          assert_response :success
          assert_includes JSON.parse(response.body).map { |t| t["id"] }, @task.id
          assert_equal "1", response.headers["X-Total-Count"]
        end

        test "index ignores an empty q" do
          get :index, params: { project_id: @project.id, q: "" }

          assert_response :success
          assert_includes JSON.parse(response.body).map { |t| t["id"] }, @task.id
        end

        test "workflow_runs returns runs json with what each run cost" do
          run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, board_task: @task)
          session = create(:terminal_session, :agent_session, user: @user, project: @project)
          create(:step_run, workflow_run: run, step: create(:step, workflow: @workflow), terminal_session: session)
          UsageStatistic.create!(terminal_session: session, cost_cents: 250)

          get :workflow_runs, params: { project_id: @project.id, id: @task.id }

          assert_response :success
          assert_equal [ [ run.id, 250 ] ], JSON.parse(response.body).map { |r| [ r["id"], r["totalCostCents"] ] }
        end

        test "trigger_workflow returns run json when service succeeds" do
          ColumnWorkflowBinding.create!(
            board_column: @col1,
            workflow: @workflow,
            trigger_mode: :manual,
            cooldown_seconds: 0
          )
          run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user, board_task: @task)
          TaskService.stubs(:trigger_workflow).returns(run)

          post :trigger_workflow, params: { project_id: @project.id, id: @task.id }

          assert_response :success
        end

        # The button authorizes the clicker but the run belongs to the assignee —
        # run.user is what the container spends, and the work on the card is
        # theirs. See TaskService#run_owner_for.
        test "trigger_workflow starts the run under the task's assignee, not the caller" do
          assignee = create(:user, :onboarding_completed, company: @company)
          @project.add_collaborator(assignee)
          # Eligible to own a run only with an agent credential in this company —
          # see TaskService#can_own_runs?.
          create(:agent_credential, user: assignee, company: @company)
          @task.update!(assignee: assignee)
          ColumnWorkflowBinding.create!(
            board_column: @col1, workflow: @workflow, trigger_mode: :manual, cooldown_seconds: 0
          )
          WorkflowService.expects(:enqueue).with(has_entries(user: assignee))
                         .returns(create(:workflow_run, workflow: @workflow, project: @project, user: assignee))

          post :trigger_workflow, params: { project_id: @project.id, id: @task.id }

          assert_response :success
        end

        # The board card's column selector calls #move, so this guards the path the
        # UI actually uses.
        test "move into an auto-bound column starts that column's workflow" do
          ColumnWorkflowBinding.create!(board_column: @col2, workflow: @workflow, trigger_mode: :auto, cooldown_seconds: 0)
          WorkflowService.expects(:enqueue).once.returns(create(:workflow_run, workflow: @workflow, project: @project, user: @user))

          patch :move, params: { project_id: @project.id, id: @task.id, column_id: @col2.id }

          assert_response :success
          assert_equal @col2.id, @task.reload.board_column_id
        end

        # Regression: board_column_id is a permitted attribute here, so a plain
        # PATCH used to relocate the card while skipping the transition record,
        # the task_moved activity and the column's auto-trigger entirely.
        test "update that changes the column moves the task, exactly as #move would" do
          ColumnWorkflowBinding.create!(board_column: @col2, workflow: @workflow, trigger_mode: :auto, cooldown_seconds: 0)
          WorkflowService.expects(:enqueue).once.returns(create(:workflow_run, workflow: @workflow, project: @project, user: @user))

          assert_difference -> { ColumnTransition.count }, 1 do
            patch :update, params: {
              project_id: @project.id, id: @task.id,
              board_task: { board_column_id: @col2.id }
            }
          end

          assert_response :success
          assert_equal @col2.id, @task.reload.board_column_id
        end

        # === bulk_actions ===

        test "bulk_actions deletes all tasks when none have active runs" do
          t2 = create(:board_task, board: @board, board_column: @col1)

          post :bulk_actions, params: {
            project_id: @project.id,
            action_type: "delete",
            task_ids: [ @task.id, t2.id ]
          }, as: :json

          assert_response :success
          body = JSON.parse(response.body)
          assert_equal [ @task.id, t2.id ].sort, body["succeeded"].sort
          assert_empty body["skipped"]
          assert_not BoardTask.exists?(@task.id)
          assert_not BoardTask.exists?(t2.id)
        end

        test "bulk_actions skips tasks with an active workflow run" do
          create(:workflow_run, workflow: @workflow, project: @project, user: @user, board_task: @task, state: "running")
          t2 = create(:board_task, board: @board, board_column: @col1)

          post :bulk_actions, params: {
            project_id: @project.id,
            action_type: "delete",
            task_ids: [ @task.id, t2.id ]
          }, as: :json

          assert_response :success
          body = JSON.parse(response.body)
          assert_equal [ t2.id ], body["succeeded"]
          assert_equal 1, body["skipped"].length
          assert_equal @task.id, body["skipped"].first["task_id"]
          assert_equal "active_run", body["skipped"].first["reason"]
          assert BoardTask.exists?(@task.id)
        end

        test "bulk_actions returns 400 when action_type is missing" do
          post :bulk_actions, params: {
            project_id: @project.id,
            task_ids: [ @task.id ]
          }, as: :json

          assert_response :bad_request
          assert_includes JSON.parse(response.body)["message"], "action_type is required"
        end

        test "bulk_actions returns 400 for unknown action_type" do
          post :bulk_actions, params: {
            project_id: @project.id,
            action_type: "nuke",
            task_ids: [ @task.id ]
          }, as: :json

          assert_response :bad_request
          assert_includes JSON.parse(response.body)["message"], "Unknown action"
        end

        test "bulk_actions returns 400 when task_ids is empty" do
          post :bulk_actions, params: {
            project_id: @project.id,
            action_type: "delete",
            task_ids: []
          }, as: :json

          assert_response :bad_request
          assert_includes JSON.parse(response.body)["message"], "task_ids is required"
        end

        test "bulk_actions returns 400 when move_to_column is missing column_id" do
          post :bulk_actions, params: {
            project_id: @project.id,
            action_type: "move_to_column",
            task_ids: [ @task.id ]
          }, as: :json

          assert_response :bad_request
          assert_includes JSON.parse(response.body)["message"], "column_id is required"
        end

        # === viewer (read-only) enforcement ===

        class ViewerTest < ActionController::TestCase
          tests Api::V1::Projects::Board::TasksController

          setup do
            @company = create(:company)
            @owner = create(:user, :onboarding_completed, company: @company)
            @project = create(:project, company: @company, owner: @owner)
            @board = create(:board, project: @project)
            @col1 = create(:board_column, board: @board, name: "Todo")
            @col2 = create(:board_column, board: @board, name: "Done")
            @task = create(:board_task, board: @board, board_column: @col1)
            @viewer = create(:user, :viewer, company: @company, email: "client@ext.com")
            @project.add_collaborator(@viewer)
            sign_in @viewer
          end

          test "viewer can read index/show/workflow_runs" do
            get :index, params: { project_id: @project.id }
            assert_response :success
            get :show, params: { project_id: @project.id, id: @task.id }
            assert_response :success
            get :workflow_runs, params: { project_id: @project.id, id: @task.id }
            assert_response :success
          end

          test "viewer create is forbidden" do
            post :create, params: { project_id: @project.id, board_task: { title: "X", board_column_id: @col1.id } }
            assert_response :forbidden
          end

          test "viewer update is forbidden" do
            patch :update, params: { project_id: @project.id, id: @task.id, board_task: { title: "Y" } }
            assert_response :forbidden
          end

          test "viewer destroy is forbidden" do
            delete :destroy, params: { project_id: @project.id, id: @task.id }
            assert_response :forbidden
          end

          test "viewer move is forbidden" do
            patch :move, params: { project_id: @project.id, id: @task.id, column_id: @col2.id }
            assert_response :forbidden
          end

          test "viewer archive is forbidden" do
            patch :archive, params: { project_id: @project.id, id: @task.id }
            assert_response :forbidden
          end

          test "viewer unarchive is forbidden" do
            patch :unarchive, params: { project_id: @project.id, id: @task.id }
            assert_response :forbidden
          end

          test "viewer trigger_workflow is forbidden" do
            post :trigger_workflow, params: { project_id: @project.id, id: @task.id }
            assert_response :forbidden
          end

          test "viewer bulk_actions is forbidden" do
            post :bulk_actions, params: {
              project_id: @project.id,
              action_type: "delete",
              task_ids: [ @task.id ]
            }, as: :json
            assert_response :forbidden
          end
        end
      end
    end
  end
  end
end
