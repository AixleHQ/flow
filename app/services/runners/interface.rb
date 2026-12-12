# frozen_string_literal: true

module Runners
  # The one module the rest of the application calls
  # (docs/design/agent-runtimes/runner-layers.md §3; test/services/runners/layering_test.rb).
  # Outside app/services/runners, code references `Runners::Interface` and the short
  # list in the layering test (`Runners::Errors`, `Runners::Reasons`, `Runners::Adapter::ReleaseContext`
  # and what that list gives a reason for), never the layers behind it:
  # `Core`, `Adapters` and `Infrastructure`.
  #
  # Every method delegates to the one method behind it, with the same arguments and the
  # same answer. This module holds no logic and no state, so a method here is the place
  # to read what an entry point may ask of the runners, and the place a layer behind it
  # can be moved without a caller noticing. A method a caller needs and this module lacks
  # is added here as a delegation.
  #
  #   Runners::Interface.acquire!(session)
  #   Runners::Interface.revoke!(machine)
  #   Runners::Interface.valid_checks(machines)
  module Interface
    module_function

    # -- A session's environment (Core::Allocation) -----------------------------------

    def acquire!(session) = Core::Allocation.acquire!(session)
    def release!(environment, session, context) = Core::Allocation.release!(environment, session, context)
    def cleanup_ready?(session, environment) = Core::Allocation.cleanup_ready?(session, environment)
    def stop_first?(environment) = Core::Allocation.stop_first?(environment)
    def sweep_abandoned! = Core::Allocation.sweep_abandoned!
    def scan_contact!(session) = Core::Allocation.scan_contact!(session)
    def reconcile! = Core::Allocation.reconcile!

    # -- Which runner a session or workflow uses (Core::Selection) --------------------

    def resolve_selection!(...) = Core::Selection.resolve!(...)
    def selection_error(...) = Core::Selection.error(...)
    def selection_refusal(...) = Core::Selection.refusal(...)
    def workflow_selection_error(...) = Core::Selection.workflow_error(...)
    def step_selection_error(...) = Core::Selection.step_error(...)

    # -- A runner's own record and health (Core::Management) --------------------------

    def runner_types = Core::Management.runner_types
    def type_catalog = Core::Management.type_catalog
    def form_attributes(...) = Core::Management.form_attributes(...)
    def permitted_attributes(...) = Core::Management.permitted_attributes(...)
    def transition_runner(runner, event) = Core::Management.transition(runner, event)
    def check_runner!(...) = Core::Management.check_runner!(...)
    def save_runner(runner) = Core::Management.save(runner)
    def check_health!(...) = Core::Management.check_health!(...)
    def machine_counts(runner) = Core::Management.machine_counts(runner)
    def list_environments(runner) = Core::Management.list_environments(runner)

    # -- Machines joining and leaving, and a runner leaving (Core::Registration) ------

    def issue_token!(...) = Core::Registration.issue_token!(...)
    def register!(...) = Core::Registration.register!(...)
    def check_in!(...) = Core::Registration.check_in!(...)
    def refresh!(credential) = Core::Registration.refresh!(credential)
    # A Revoke of one machine on the runner page. False for a machine that is already gone.
    def revoke!(environment) = Core::Registration.revoke!(environment)
    # The machine's own `aixle-runner unregister`. False for a machine that is already gone.
    def unregister!(environment) = Core::Registration.unregister!(environment)
    def revoke_runner!(runner) = Core::Registration.revoke_runner!(runner)
    def delete_runner!(runner) = Core::Registration.delete_runner!(runner)
    def finish_pending_retirements! = Core::Registration.finish_pending_retirements!
    def reported_keys = Core::Registration::REPORTED

    # -- The gateway the machines talk to (Infrastructure::Gateway) -------------------

    def gateway_url = Infrastructure::Gateway::Platform.gateway_url
    def valid_protocol?(schema, body) = Infrastructure::Gateway::ProtocolSchema.valid?(schema, body)
    def valid_version?(version) = Infrastructure::Gateway::Version.valid?(version)
    def record_liveness!(...) = Infrastructure::Gateway::Liveness.record!(...)
    def render_install_script(...) = Infrastructure::Gateway::InstallScript.render(...)

    def protocol_supported?(protocol) = Infrastructure::Gateway::Release.protocol_supported?(protocol)
    def protocol_supported = Infrastructure::Gateway::Release.protocol_supported
    def unsupported_version?(version) = Infrastructure::Gateway::Release.unsupported_version?(version)
    def below_recommended?(version) = Infrastructure::Gateway::Release.below_recommended?(version)
    def min_version = Infrastructure::Gateway::Release.min_version
    def recommended_version = Infrastructure::Gateway::Release.pins.recommended_version
    def validate_release_pins! = Infrastructure::Gateway::Release.pins
    def release_binary(version, platform) = Infrastructure::Gateway::Release.binary(version, platform)
    def release_checksums(version) = Infrastructure::Gateway::Release.checksums(version)
    def update_for(...) = Infrastructure::Gateway::Release.update_for(...)

    # The callback proxy a session's container reaches the platform through.
    def proxy_route(name) = Infrastructure::Gateway::Proxy.route(name)
    def proxy_upstream_url(...) = Infrastructure::Gateway::Proxy.upstream_url(...)
    def proxy_key_header(route) = Infrastructure::Gateway::Proxy.key_header(route)
    def proxy_holder(...) = Infrastructure::Gateway::Proxy.holder(...)
    def proxy_local_url(name, session) = Infrastructure::Gateway::Proxy.local_url(name, session)
    def proxy_port(session) = Infrastructure::Gateway::Proxy.port(session)
    def proxy_settings_problems = Infrastructure::Gateway::Proxy.settings_problems

    # What a session's op uploads go through.
    def result_uploads_available? = Infrastructure::Gateway::ResultUploads.available?
    def result_uploads_budget = Infrastructure::Gateway::ResultUploads.budget
    def issue_result_uploads(...) = Infrastructure::Gateway::ResultUploads.issue(...)
    def result_uploads_payload(slots) = Infrastructure::Gateway::ResultUploads.payload(slots)
    def claim_result_upload(...) = Infrastructure::Gateway::ResultUploads.claim(...)
    def discard_result_uploads(removable) = Infrastructure::Gateway::ResultUploads.discard(removable)

    # -- Credentials a machine presents (Infrastructure::Credentials) -----------------

    def usable_credential(...) = Infrastructure::Credentials::Tokens.usable(...)
    def refreshable_credential(token) = Infrastructure::Credentials::Tokens.refreshable(token)
    def record_credential_use!(credential) = Infrastructure::Credentials::Tokens.record_use!(credential)

    # -- The op queue (Infrastructure::Operations) ------------------------------------

    def max_poll_wait = Infrastructure::Operations::Queue::MAX_WAIT
    def poll_operations(...) = Infrastructure::Operations::Queue.poll(...)
    def wake_channel(environment_id) = Infrastructure::Operations::Queue.channel_for(environment_id)
    def record_operation_result!(...) = Infrastructure::Operations::Queue.record_result!(...)
    def expire_overdue_operations! = Infrastructure::Operations::Queue.expire_overdue!
    def prune_operations! = Infrastructure::Operations::Queue.prune!
    def run_operation(...) = Infrastructure::Operations::Run.call(...)
    def no_session_container_outcome(op) = Infrastructure::Operations::Outcome.no_session_container(op)

    # -- The relay (Infrastructure::Relay) --------------------------------------------

    def valid_checks(machines) = Infrastructure::Relay::Checks.valid(machines)
    def route_for(...) = Infrastructure::Relay::Route.describe(...)
    def issue_tunnel_ticket(...) = Infrastructure::Relay::TunnelTicket.issue(...)
    def tunnel_env_vars(session) = Infrastructure::Relay::Tunnel.env_vars(session)
    def tunnel_ports(session) = Infrastructure::Relay::Tunnel.ports(session)
    def host_pane_shell = Infrastructure::Gateway::HostMode::PANE_SHELL
    def host_session?(session) = Infrastructure::Gateway::HostMode.session?(session)
    def session_start_request(...) = Infrastructure::Operations::SessionCalls.start_request(...)
    def session_stop_op(session) = Infrastructure::Operations::SessionCalls.stop_op(session)
    def tunnel_settings_problems = Infrastructure::Relay::Tunnel.settings_problems
    def session_ended(session_id) = Infrastructure::Relay::Signals.session_ended(session_id)

    # -- A runner's config (Infrastructure::ConfigSchema) -----------------------------

    def config_value(config, path) = Infrastructure::ConfigSchema.value(config, path)
    def image_reference(override, image_name) = Infrastructure::ConfigSchema.image_reference(override, image_name)
  end
end
