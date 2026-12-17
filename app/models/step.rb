# frozen_string_literal: true

class Step < ApplicationRecord
  include AnalyticsTracked

  # Steps a template or a new workflow arrives with are part of creating it,
  # not an edit to it.
  after_create_commit { report_workflow_edit("step_added") unless workflow_just_created? }
  after_update_commit do
    if saved_change_to_deleted_at? && deleted_at.present?
      report_workflow_edit("step_removed")
    elsif saved_change_to_position?
      report_workflow_edit("reordered")
    elsif saved_change_to_instructions?
      report_workflow_edit("instructions")
    end
  end

  extend Enumerize
  include ProjectOwnedReferences
  include DecodesHtmlEntities
  include ResourceLists
  include RunnerReference

  SUPPORTED_AGENT_RUNTIMES = CompanyMembership::AVAILABLE_AGENTS
  # OpenCode names a model by its provider, `opencode-go/minimax-m4`.
  MODEL_ID_FORMAT = %r{\A[a-z0-9][a-z0-9._:/-]*\z}
  # MODEL_ID_FORMAT as a JSON Schema pattern, for the MCP tools that take a model.
  MODEL_ID_JSON_PATTERN = "^[a-z0-9][a-z0-9._:/-]*$"
  MAX_RETRIES = 10

  belongs_to :workflow
  belongs_to :agent, optional: true
  # On a draft's step: the step of the original workflow it was copied from.
  belongs_to :origin_step, class_name: "Step", optional: true

  has_many :step_runs, dependent: :destroy
  has_many :sub_steps, -> { order(:position) }, dependent: :destroy
  has_many :resource_links, -> { order(:position) }, class_name: "StepResourceLink", inverse_of: :step
  resource_lists :resource_links

  accepts_nested_attributes_for :sub_steps, allow_destroy: true

  enumerize :skip_policy, in: %i[never if_outputs_exist manual], default: :never
  enumerize :on_failure, in: %i[retry skip fail], default: :fail
  # How the step's sessions run: as a chat or in the CLI's terminal. Nil leaves it to the
  # profile of the person the run belongs to (Sessions::Chat::Bridge.interface_for).
  enumerize :interface, in: Sessions::Chat::Bridge::INTERFACES

  decodes_html_entities :name
  normalizes :reasoning_effort, with: ->(value) { value.to_s.strip.presence }

  validates :name, presence: true
  validates :position, presence: true, uniqueness: { scope: :workflow_id }
  validates :preferred_model, format: { with: MODEL_ID_FORMAT, message: "invalid model ID format" }, allow_nil: true
  validates :required_agent_runtime, inclusion: { in: SUPPORTED_AGENT_RUNTIMES }, allow_nil: true
  validates :max_retries, numericality: { only_integer: true, in: 0..MAX_RETRIES }
  # A level needs an explicit runtime and preferred model and must be one that pair
  # takes. Clearing either while a level is set is refused, so the caller clears the
  # level with it.
  validates :reasoning_effort, reasoning_effort: { runtime: :required_agent_runtime, model: :preferred_model }
  validate :depends_on_step_ids_valid
  validate :config_item_ids_belong_to_project
  validate :resource_ids_belong_to_project
  validate :instruction_references_belong_to_project

  default_scope { order(:position) }

  scope :not_deleted, -> { where(deleted_at: nil) }

  before_validation :assign_next_position, on: :create
  before_validation :normalize_asset_specs
  before_validation :retry_at_least_once

  def soft_delete!
    update_column(:deleted_at, Time.current)
  end

  def deleted?
    deleted_at.present?
  end

  # Always a soft delete: a version snapshot names steps by id, and a revert
  # brings one back by clearing `deleted_at` — a hard-deleted id would leave the
  # snapshot's `depends_on_step_ids` pointing at nothing.
  def destroy
    dependent = workflow.steps.not_deleted.where.not(id: id)
                        .where("depends_on_step_ids @> ?::jsonb", [ id ].to_json)
    if dependent.any?
      errors.add(:base, "Cannot delete step: #{dependent.pluck(:name).join(', ')} depend on it")
      return false
    end

    soft_delete!
    self
  end

  def dependency_steps
    return Step.none if depends_on_step_ids.blank?

    workflow.steps.not_deleted.where(id: depends_on_step_ids)
  end

  def root?
    depends_on_step_ids.blank?
  end

  # Every live step this one runs after, directly or through others, nearest first.
  def upstream_step_ids
    edges = workflow.steps.not_deleted.pluck(:id, :depends_on_step_ids).to_h
    edges[id] = depends_on_step_ids
    DataFlow::Graph.new(edges).upstream(id).map(&:to_i) & edges.keys
  end

  def input_specs = DataFlow::AssetSpec.list(input_asset_specs)

  def output_specs = DataFlow::AssetSpec.list(output_asset_specs)

  def self.ransackable_attributes(_auth_object = nil)
    %w[name position created_at updated_at]
  end

  def self.ransackable_associations(_auth_object = nil)
    %w[workflow agent sub_steps]
  end

  # RunnerReference: a step names a runner of its workflow's project, or of that
  # project's company. A System workflow has no project, so its steps run hosted.
  def runner_project = workflow&.runner_project

  private

  def analytics_project = workflow && Project.find_by(id: workflow.project_id)

  def report_workflow_edit(change)
    report_analytics("workflow_edited", change: change)
  end

  # A template install and the builder write a workflow and its steps in one go;
  # a step written within seconds of its workflow came with it.
  def workflow_just_created?
    Current.analytics_origin == "template" || workflow.nil? || (created_at - workflow.created_at) < 5.seconds
  end

  # Appending is the server's job. A soft-deleted step keeps its position and
  # the unique (workflow_id, position) index still covers it, so the next free
  # slot has to be read from every row — a client that counts only the steps it
  # can see lands on a deleted one's number and the insert fails.
  def assign_next_position
    return if position.present?

    self.position = workflow&.steps&.maximum(:position).to_i + 1
  end

  # A step may only name config items of its workflow's own project — the ids
  # decide what `get_config_item` will decrypt for the step's session, so they
  # are never taken on trust from the request that set them.
  def config_item_ids_belong_to_project
    return unless resource_list_changed?(:config_item_ids) && config_item_ids.present?

    unless workflow&.scope_type == "Project"
      errors.add(:config_item_ids, "can only be set on a project-scoped workflow")
      return
    end

    foreign = ConfigItem.where(id: config_item_ids)
                        .where.not(scope_type: "Project", scope_id: workflow.scope_id).pluck(:id)
    return if foreign.empty?

    errors.add(:config_item_ids, "contains items outside this project: #{foreign.sort.join(', ')}")
  end

  STEP_RESOURCES = {
    tool_ids: :tools, skill_ids: :skills, mcp_server_ids: :mcp_servers,
    asset_ids: :assets, repository_ids: :repositories, aws_oidc_role_ids: :aws_oidc_roles,
    google_role_ids: :google_roles, azure_role_ids: :azure_roles,
    integration_ids: :integrations, tracker_ids: :trackers, page_ids: :pages, edit_page_ids: :pages
  }.freeze

  def resource_ids_belong_to_project
    if workflow&.scope_type == "System"
      errors.add(:integration_ids, "cannot be set on a system workflow") if resource_list_changed?(:integration_ids) && self[:integration_ids].present?
      errors.add(:tracker_ids, "cannot be set on a system workflow") if resource_list_changed?(:tracker_ids) && self[:tracker_ids].present?
      return
    end
    return unless workflow&.scope_type == "Project"

    if will_save_change_to_agent_id?
      validate_owned_ids(workflow.scope, :agents, :agent_id, agent_id_in_database, agent_id)
    end
    if resource_list_changed?(:integration_ids)
      validate_attachable_integrations(:integration_ids, linked_ids(:integration_ids), self[:integration_ids])
    end
    STEP_RESOURCES.each do |list, kind|
      next unless resource_list_changed?(list)

      validate_owned_ids(workflow.scope, kind, list, linked_ids(list), self[list], lenient: !ProjectOwnedReferences::STRICT_KINDS.include?(kind))
    end
  end

  # Stored the way every reader parses them (DataFlow::AssetSpec): an array of
  # hashes, names without a container prefix — including the rows an older
  # builder saved as a JSON string, the next time anything saves the step.
  def normalize_asset_specs
    %w[input_asset_specs output_asset_specs].each do |column|
      next unless self[column].is_a?(String) || will_save_change_to_attribute?(column)

      self[column] = DataFlow::AssetSpec.list(self[column]).map(&:to_h)
    end
  end

  # WorkflowExecutionWorkflow retries only while max_retries is positive, so a
  # step set to retry with 0 would just fail. Raised rather than refused: old
  # version snapshots and templates hold that pair and must still restore.
  def retry_at_least_once
    self.max_retries = 1 if on_failure == "retry" && max_retries == 0
  end

  REFERENCE_OWNERS = {
    "asset" => :assets, "mcp" => :mcp_servers, "tool" => :tools, "skill" => :skills, "config_item" => :config_items
  }.freeze

  # A reference token binds a resource the same way the id columns do, so it is
  # held to the same ownership rule — only for ids the change adds, as with the
  # columns.
  def instruction_references_belong_to_project
    return unless workflow&.scope_type == "Project" && will_save_change_to_instructions?

    REFERENCE_OWNERS.each do |type, kind|
      added = InstructionReferences.ids(instructions, type) - InstructionReferences.ids(instructions_in_database, type)
      foreign = ProjectOwnedReferences.foreign_ids(workflow.scope, kind, added)
      next if foreign.empty?

      errors.add(:instructions, "reference #{kind.to_s.tr('_', ' ')} outside this project: #{foreign.sort.join(', ')}")
    end
  end

  def depends_on_step_ids_valid
    return if depends_on_step_ids.blank?

    if depends_on_step_ids.include?(id)
      errors.add(:depends_on_step_ids, "cannot include self")
      return
    end

    siblings = workflow.steps.not_deleted.where.not(id: id).pluck(:id, :name, :depends_on_step_ids)
    invalid_ids = depends_on_step_ids - siblings.map(&:first)
    if invalid_ids.any?
      errors.add(:depends_on_step_ids, "contains invalid step ids: #{invalid_ids.join(', ')}")
      return
    end

    cycle = dependency_cycle(siblings)
    errors.add(:depends_on_step_ids, "would create a cycle: #{cycle.join(' → ')}") if cycle
  end

  # A run starts only the steps whose dependencies have all finished, so steps
  # that wait on each other never start, and the run ends with them still pending.
  def dependency_cycle(siblings)
    return nil if new_record?

    names = siblings.to_h { |step_id, step_name, _| [ step_id, step_name ] }.merge(id => name)
    graph = siblings.to_h { |step_id, _, deps| [ step_id, Array(deps) ] }.merge(id => depends_on_step_ids)
    path = path_back_to_self(graph)
    path&.map { |step_id| names[step_id] }
  end

  def path_back_to_self(graph)
    stack = [ [ id, [ id ] ] ]
    seen = Set.new
    until stack.empty?
      step_id, path = stack.pop
      graph.fetch(step_id, []).each do |dep|
        return path + [ id ] if dep == id
        next unless seen.add?(dep)

        stack.push([ dep, path + [ dep ] ])
      end
    end
    nil
  end
end
