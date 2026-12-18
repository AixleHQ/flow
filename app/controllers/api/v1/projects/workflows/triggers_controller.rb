# frozen_string_literal: true

module Api
  module V1
    module Projects
      module Workflows
        # CRUD for a workflow's triggers — the single home for "how this workflow
        # launches". Manages two record kinds behind one unified API:
        #   • column  → ColumnWorkflowBinding (a card entering a board column)
        #   • event   → TriggerBinding (chat / webhook / schedule / tracker / custom event)
        # A webhook trigger additionally provisions a generic WebhookEndpoint and
        # returns its URL + secret; an email trigger, an address (EmailInbox).
        class TriggersController < Workflows::ApplicationController
          # An archived workflow opens read-only in the builder and still shows its
          # triggers; every write below goes through `current_workflow`, active ones only.
          def index
            render json: { triggers: serialized_triggers(current_project.workflows.find(params[:workflow_id])),
                           run_as: WorkflowTriggers::RunAs.options(current_project, policy(policy_method_params)) }
          end

          def create
            kind = params.dig(:trigger, :kind).to_s
            unless WorkflowTriggers::Creator::KINDS.include?(kind)
              return render json: { errors: [ "Unsupported trigger kind: #{kind}" ] }, status: :unprocessable_entity
            end
            authorize(policy_method_params, :change_run_as?) if kind != "column" && run_as_team_id.present?

            result = WorkflowTriggers::Creator.call(
              project: current_project, workflow: current_workflow, user: current_user,
              kind: kind, attributes: creator_attributes(kind)
            )
            render json: serialize_result(result), status: :created
          rescue WorkflowTriggers::Creator::BoardMissingError
            render json: { errors: [ "This project has no board. Create a board before adding a column trigger." ] }, status: :unprocessable_entity
          rescue WorkflowTriggers::Creator::UnsupportedKindError => e
            render json: { errors: [ e.message ] }, status: :unprocessable_entity
          rescue ActiveRecord::RecordInvalid => e
            render json: { errors: e.record.errors.full_messages }, status: :unprocessable_entity
          rescue Temporalio::Error => e
            # Schedule triggers reconcile onto Temporal synchronously on save; the
            # binding is persisted but scheduling failed. Surface it (the user can
            # re-save to retry; the worker-boot sync also re-reconciles).
            Rails.logger.error("[triggers] Temporal scheduling failed: #{e.message}")
            render json: { errors: [ "Trigger saved, but scheduling it failed — re-save to retry. (#{e.message})" ] }, status: :bad_gateway
          end

          def update
            run_as_user_id = params.dig(:trigger, :run_as_user_id).presence
            team_given = params[:trigger].respond_to?(:key?) && params[:trigger].key?(:run_as_team_id)

            case params[:kind].to_s
            when "column"
              if run_as_user_id || team_given
                return render json: { errors: [ "A column trigger runs as the person the card is on — it has no Run as to change" ] },
                              status: :unprocessable_entity
              end

              binding = column_bindings(current_workflow).find(params[:id])
              binding.update!(column_binding_params)
              render json: serializer.column(binding)
            else
              authorize(policy_method_params, :change_run_as?) if run_as_user_id || team_given
              binding = current_workflow.trigger_bindings.find(params[:id])
              binding.assign_attributes(trigger_binding_params)
              binding.assign_chat_provider(params.dig(:trigger, :chat_provider))
              team_id = team_given ? run_as_team_id : WorkflowTriggers::RunAs::KEEP_TEAM
              WorkflowTriggers::RunAs.save!(binding, actor: current_user, user_id: run_as_user_id, team_id: team_id,
                                                     request: request) do
                ActiveRecord::Base.transaction do
                  binding.email_inbox.update!(email_inbox_params) if binding.email? && binding.email_inbox && email_inbox_params.present?
                  binding.save_checking_chat!
                end
              end
              render json: serialize_binding(binding)
            end
          rescue ActiveRecord::RecordInvalid => e
            render json: { errors: e.record.errors.full_messages }, status: :unprocessable_entity
          rescue Temporalio::Error => e
            # Schedule triggers reconcile onto Temporal synchronously on save; the
            # binding is persisted but scheduling failed. Surface it (the user can
            # re-save to retry; the worker-boot sync also re-reconciles).
            Rails.logger.error("[triggers] Temporal scheduling failed: #{e.message}")
            render json: { errors: [ "Trigger saved, but scheduling it failed — re-save to retry. (#{e.message})" ] }, status: :bad_gateway
          end

          # A new address for an email trigger; the old one stops at once.
          def rotate_email_address
            binding = email_binding
            binding.email_inbox.rotate_address!
            render json: serialize_binding(binding.reload)
          end

          # Lets a paused address send replies again.
          def resume_email_replies
            binding = email_binding
            binding.email_inbox.resume_replies!
            render json: serialize_binding(binding.reload)
          end

          # The address's journal, newest first: Recent emails.
          def emails
            binding = current_project.workflows.find(params[:workflow_id]).trigger_bindings.find(params[:id])
            inbox = binding.email? && binding.email_inbox
            return render(json: { emails: [] }) unless inbox

            rows = inbox.email_messages.includes(:board_task).order(created_at: :desc, id: :desc).limit(EMAILS_LIMIT).to_a
            outcomes = EmailTriggers::Outcomes.call(rows)
            replies = rows.select { |row| !row.inbound? && row.ses_message_id }.index_by(&:ses_message_id)
            render json: { emails: rows.map { |row| serialize_email(row, outcomes[row.id], bounced_reply(row, replies)) } }
          end

          def destroy
            case params[:kind].to_s
            when "column"
              column_bindings(current_workflow).find(params[:id]).destroy
            else
              current_workflow.trigger_bindings.find(params[:id]).destroy
            end
            head :no_content
          end

          EMAILS_LIMIT = 50

          private

          def email_binding
            binding = current_workflow.trigger_bindings.find(params[:id])
            raise ActiveRecord::RecordNotFound, "not an email trigger" unless binding.email? && binding.email_inbox

            binding
          end

          def email_inbox_params
            return {} unless params[:trigger].respond_to?(:key?) && params[:trigger][:email].present?

            params.require(:trigger).require(:email).permit(:sender_policy, :sender_name, allowed_senders: []).to_h
          end

          def serialize_email(row, outcome, reply)
            {
              id: row.id, direction: row.direction.to_s, from: row.from_address,
              to: row.to_addresses, cc: row.cc_addresses, subject: row.subject, status: row.status,
              drop_reason: row.drop_reason, outcome: outcome&.status, created_at: row.created_at.iso8601,
              recipients: row.delivery_report.sort.map { |address, entry| { address: address, status: entry["status"], detail: entry["detail"] } },
              workflow_run_id: outcome&.workflow_run_id || row.workflow_run_id || reply&.workflow_run_id,
              board_task_number: (row.board_task || reply&.board_task)&.number
            }
          end

          # A bounce report answers the reply whose Message-ID SES gave it:
          # <SES message id>@<region>.amazonses.com.
          def bounced_reply(row, replies)
            return nil unless row.inbound? && row.delivery_report.present? && row.in_reply_to

            replies[row.in_reply_to.split("@", 2).first]
          end

          # ---- creation ----

          def creator_attributes(kind)
            trigger = params.require(:trigger)
            return trigger.permit(:board_column_id, :trigger_mode, :cooldown_seconds).to_h if kind == "column"

            trigger_binding_params.to_h.merge(trigger.permit(:event_type, :chat_provider, :verification_strategy, :secret).to_h)
                                  .merge(run_as_team_id: run_as_team_id)
                                  .merge(email: trigger.fetch(:email, {}).permit(:sender_policy, :sender_name,
                                                                                  allowed_senders: []).to_h)
          end

          def run_as_team_id
            params.dig(:trigger, :run_as_team_id).presence
          end

          def serialize_result(result)
            return serializer.column(result.trigger) if result.kind == "column"

            endpoint = result.webhook_endpoint
            payload = serialize_binding(result.trigger, endpoint: endpoint)
            # The secret is shown once, on create.
            endpoint ? payload.merge(webhook_secret: endpoint.secret) : payload
          end

          # ---- params ----

          def trigger_binding_params
            params.require(:trigger).permit(
              :name, :trigger_mode, :enabled, :cooldown_seconds, :status_reporting,
              :subject_policy, :subject_column_id, :subject_title_template, :project_tracker_id, :repository_id, :aixle_changes,
              :copy_attachments, :chat_channel_id, :clickable_by, :lock_buttons,
              filter_predicate: {}, schedule_config: %i[cron timezone skip_while_running]
            )
          end

          def column_binding_params
            params.require(:trigger).permit(:trigger_mode, :cooldown_seconds)
          end

          # ---- serialization ----

          def serialized_triggers(workflow)
            bindings = workflow.trigger_bindings.includes(:created_by, :run_as_team, :workflow, :chat_conversation, :email_inbox)
                               .order(:created_at).to_a
            event_serializer = WorkflowTriggers::Serializer.new(webhook_endpoints: WorkflowTriggers::Serializer.endpoints_for(bindings))
            column_bindings(workflow).includes(:board_column, :created_by, :workflow).map { |b| serializer.column(b) } +
              bindings.map { |b| event_serializer.binding(b) }
          end

          def serializer
            @serializer ||= WorkflowTriggers::Serializer.new
          end

          def serialize_binding(binding, endpoint: nil)
            endpoints = endpoint ? { binding.event_type => endpoint } : WorkflowTriggers::Serializer.endpoints_for([ binding ])
            WorkflowTriggers::Serializer.new(webhook_endpoints: endpoints).binding(binding)
          end

          def column_bindings(workflow)
            ColumnWorkflowBinding
              .joins(board_column: :board)
              .where(boards: { project_id: current_project.id }, workflow_id: workflow.id)
          end
        end
      end
    end
  end
end
