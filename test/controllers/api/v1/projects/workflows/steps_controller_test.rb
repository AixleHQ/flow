# frozen_string_literal: true

require "test_helper"

module Api
  module V1
    module Projects
      module Workflows
        class StepsControllerTest < ActionController::TestCase
          setup do
            @company = create(:company)
            @user = create(:user, :onboarding_completed, company: @company)
            @project = create(:project, company: @company, owner: @user)
            @workflow = create(:workflow, scope: @project)
            @step = create(:step, workflow: @workflow, position: 1)
            sign_in @user
          end

          test "index returns steps json" do
            get :index, params: { project_id: @project.id, workflow_id: @workflow.id }

            assert_response :success
          end

          test "show returns step json" do
            get :show, params: { project_id: @project.id, workflow_id: @workflow.id, id: @step.id }

            assert_response :success
          end

          test "create returns created step" do
            post :create, params: {
              project_id: @project.id,
              workflow_id: @workflow.id,
              step: {
                name: "p_step",
                instructions: "Run",
                position: 2
              }
            }

            assert_response :created
          end

          # The builder no longer sends one: soft-deleted steps stay in the
          # unique (workflow, position) index but never reach the list it counts
          # from, so any number it derived collided with a deleted step.
          test "create appends the step when the client sends no position" do
            post :create, params: {
              project_id: @project.id, workflow_id: @workflow.id,
              step: { name: "appended", instructions: "Run" }
            }

            assert_response :created
            assert_equal 2, response.parsed_body["position"]
          end

          # A caller that does send one and gets it wrong deserves an answer, not
          # the 500 this used to be — create was the only action not rescuing.
          test "create reports a taken position instead of failing the request" do
            post :create, params: {
              project_id: @project.id, workflow_id: @workflow.id,
              step: { name: "clash", instructions: "Run", position: @step.position }
            }

            assert_response :unprocessable_entity
            assert_match(/position/i, response.parsed_body["errors"].to_sentence)
          end

          test "update returns step json" do
            patch :update, params: {
              project_id: @project.id,
              workflow_id: @workflow.id,
              id: @step.id,
              step: { instructions: "U" }
            }

            assert_response :success
          end

          # The builder's resource pickers PATCH these two lists and nothing else
          # writes them, so an id dropped from the permit list would fail silently:
          # the request still succeeds and the selection just never persists.
          test "update persists the repository and asset selections the builder sends" do
            repository = create(:repository, scope: @project)
            asset = create(:asset, scope: @project)

            patch :update, params: {
              project_id: @project.id,
              workflow_id: @workflow.id,
              id: @step.id,
              step: { repository_ids: [ repository.id ], asset_ids: [ asset.id ] }
            }, as: :json

            assert_response :success
            @step.reload
            assert_equal [ repository.id ], @step.repository_ids
            assert_equal [ asset.id ], @step.asset_ids
          end

          test "destroy soft-deletes the step" do
            delete :destroy, params: {
              project_id: @project.id,
              workflow_id: @workflow.id,
              id: @step.id
            }

            assert_response :no_content
            assert @step.reload.deleted?
          end

          # == runner_id (DESIGN.md §3.3): the same selection check as the aggregate save and MCP ==

          test "create refuses a step runner while external runners are off" do
            runner = create(:runner, company: @company, created_by: @user)

            assert_no_difference -> { @workflow.steps.count } do
              with_feature(:external_runners, false, company: @company) do
                post :create, params: { project_id: @project.id, workflow_id: @workflow.id,
                                        step: { name: "On a runner", position: 2, runner_id: runner.id } }
              end
            end

            assert_response :unprocessable_entity
            assert_match(/not enabled/i, response.parsed_body["errors"].join)
          end

          test "create refuses a step runner the project cannot use" do
            assert_no_difference -> { @workflow.steps.count } do
              with_feature(:external_runners, true, company: @company) do
                post :create, params: { project_id: @project.id, workflow_id: @workflow.id,
                                        step: { name: "On a runner", position: 2, runner_id: 0 } }
              end
            end

            assert_response :unprocessable_entity
            assert_match(/not available/, response.parsed_body["errors"].join)
          end

          test "update refuses a step runner while external runners are off" do
            runner = create(:runner, company: @company, created_by: @user)

            with_feature(:external_runners, false, company: @company) do
              patch :update, params: { project_id: @project.id, workflow_id: @workflow.id, id: @step.id,
                                       step: { runner_id: runner.id } }
            end

            assert_response :unprocessable_entity
            assert_nil @step.reload.runner_id
          end

          test "update leaves a stale step runner reference and clears it with the flag off" do
            runner = create(:runner, company: @company, created_by: @user)
            @step.update!(runner_id: runner.id)

            with_feature(:external_runners, false, company: @company) do
              patch :update, params: { project_id: @project.id, workflow_id: @workflow.id, id: @step.id,
                                       step: { name: "Renamed", runner_id: runner.id } }
              assert_response :success
              assert_equal runner.id, @step.reload.runner_id

              patch :update, params: { project_id: @project.id, workflow_id: @workflow.id, id: @step.id,
                                       step: { runner_id: nil } }
              assert_response :success
            end

            assert_nil @step.reload.runner_id
          end

          test "reorder returns ok" do
            s2 = create(:step, workflow: @workflow, position: 2)

            patch :reorder, params: {
              project_id: @project.id,
              workflow_id: @workflow.id,
              positions: { @step.id.to_s => "1", s2.id.to_s => "2" }
            }

            assert_response :success
          end
        end
      end
    end
  end
end
