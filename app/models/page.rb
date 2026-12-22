# frozen_string_literal: true

# A page on the pages domain (docs/design/interactive-pages.md): its content versions,
# its password and, when chat is on, the page agent that answers it. Served by the
# `pages` service, never by this app.
class Page < ApplicationRecord
  include Encryptable
  extend Enumerize

  encryption_key :integrations_key
  encrypted_column :encrypted_password

  # nil is a page that never expires, so only a page made without a word on it gets the default.
  attribute :expires_at, default: -> { Settings.pages.expiry_days.to_i.days.from_now }

  PUBLIC_ID_LENGTH = 12
  PUBLIC_ID_FORMAT = /\A[a-z0-9]{10,32}\z/
  PASSWORD_LENGTH = 24
  MIN_PASSWORD_LENGTH = 12
  REPLY_TIMEOUT = 20.minutes

  belongs_to :project
  belongs_to :setup_step, class_name: "Step", optional: true
  belongs_to :owner, class_name: "User", optional: true
  belongs_to :created_by, class_name: "User", optional: true
  belongs_to :author_session, class_name: "TerminalSession", optional: true
  belongs_to :author_step_run, class_name: "StepRun", optional: true
  belongs_to :workflow_run, optional: true
  belongs_to :board_task, optional: true
  belongs_to :current_session, class_name: "TerminalSession", optional: true

  has_many :versions, -> { order(:number) }, class_name: "PageVersion", inverse_of: :page, dependent: :delete_all
  has_many :messages, class_name: "PageMessage", inverse_of: :page, dependent: :delete_all
  has_many :reviews, class_name: "PageReview", inverse_of: :page, dependent: :destroy
  has_many :session_pages, dependent: :delete_all

  enumerize :state, in: %i[enabled paused off], default: :enabled, predicates: true, scope: true
  enumerize :chat_enabled_via, in: %i[person step]

  validates :title, presence: true, length: { maximum: 200 }
  validates :public_id, presence: true, uniqueness: true, format: { with: PUBLIC_ID_FORMAT }
  validates :encrypted_password, presence: true
  validates :brief, length: { maximum: 4_000 }
  validates :suspend_after_minutes, numericality: { only_integer: true, in: 15..1_380 }, allow_nil: true
  validate :setup_step_belongs_to_project

  before_validation :assign_defaults, on: :create
  before_update :replace_password, if: -> { will_save_change_to_password_access?(to: false) }

  scope :live, -> { with_state(:enabled).where(taken_down_at: nil).where("pages.expires_at IS NULL OR pages.expires_at > ?", Time.current) }
  scope :shared_with, lambda { |company|
    where(shared_with_company: true).joins(:project)
                                    .where(projects: { company_id: company.id }).merge(Project.without_state(:archived))
  }

  def self.generate_public_id
    loop do
      id = SecureRandom.alphanumeric(PUBLIC_ID_LENGTH).downcase
      return id unless exists?(public_id: id)
    end
  end

  def self.generate_password
    SecureRandom.alphanumeric(PASSWORD_LENGTH)
  end

  def password
    decrypt_secret(encrypted_password, column: "encrypted_password")
  end

  # A new password kills every access link and every remembered browser at once:
  # the access cookie carries the version it was issued for (§6.3).
  def password=(value)
    self.encrypted_password = encrypt_secret(value.to_s, column: "encrypted_password")
    self.password_version = password_version.to_i + 1 if persisted?
  end

  def password_matches?(candidate)
    return false if candidate.blank? || !password_access?

    ActiveSupport::SecurityUtils.secure_compare(Digest::SHA256.hexdigest(candidate.to_s), Digest::SHA256.hexdigest(password.to_s))
  end

  def regenerate_password!
    update!(password: self.class.generate_password)
  end

  def expired?(now = Time.current)
    expires_at.present? && expires_at <= now
  end

  def taken_down?
    taken_down_at.present?
  end

  # Whether it works in full: served, chat may answer, sessions may take it as an input.
  def live?
    enabled? && served?
  end

  # Whether the pages domain serves its content: a paused page stays readable.
  def served?
    !off? && !taken_down? && !expired?
  end

  def latest
    versions.last
  end

  def open_review
    reviews.find_by(state: "open")
  end

  def url
    Pages::Urls.page_url(self)
  end

  def link_with_password
    "#{url}#key=#{password}"
  end

  # Who reads the page and writes in its chat, as its agent and its owner are told.
  def audience
    password_access? ? "anyone with the page's password" : "anyone who can open the page in Flow"
  end

  # The chat's status for visitors (§6.5): none, starting, ready, working,
  # suspended, waking, paused.
  def chat_status
    return "paused" if paused?
    return "none" unless chat_enabled?

    session = current_session
    if session.nil? || (session.ended? && !session.suspended?)
      return messages.exists?(state: "queued") ? "starting" : "none"
    end
    return "suspended" if session.suspended? || session.finishing?
    return session.restored_from_session_id ? "waking" : "starting" unless session.ready?

    agent_working? ? "working" : "ready"
  end

  # Something was delivered to the agent that it has not answered yet. A turn that ends
  # without `page_reply` would hold the queue for ever, so a delivery stops counting
  # after REPLY_TIMEOUT.
  def agent_working?(now: Time.current)
    since = [ last_reply_at, now - REPLY_TIMEOUT ].compact.max
    messages.where(role: %w[visitor member], state: "delivered").exists?([ "delivered_at > ?", since ])
  end

  def waiting_count
    messages.where(state: "queued").count
  end

  def last_reply_at
    messages.where(role: "agent").maximum(:created_at)
  end

  def next_message_number!
    with_lock do
      increment!(:message_seq)
      message_seq
    end
  end

  def storage_prefix
    "pages/#{public_id}"
  end

  private

  def assign_defaults
    self.public_id ||= self.class.generate_public_id
    self.encrypted_password ||= encrypt_secret(self.class.generate_password, column: "encrypted_password")
  end

  # Closing password access ends every link and remembered browser, and turning it back
  # on later must not bring the old ones back.
  def replace_password
    self.password = self.class.generate_password
  end

  def setup_step_belongs_to_project
    return unless setup_step

    workflow = setup_step.workflow
    return if workflow&.scope_type == "Project" && workflow.scope_id == project_id && workflow.draft_of_id.nil?

    errors.add(:setup_step, "must be a step of this project")
  end
end
