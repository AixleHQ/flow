# frozen_string_literal: true

# An address an email trigger listens on: `<local_part>@<inbound domain>`
# (docs/design/email-triggers.md §5.1). The random half of the local part is
# the capability; changing the address issues a new one and the old stops at once.
class EmailInbox < ApplicationRecord
  extend Enumerize

  PREFIX_MAX = 24
  RANDOM_LENGTH = 10
  RANDOM_ALPHABET = [ *"a".."z", *"2".."7" ].freeze
  LOCAL_PART = /\A[a-z0-9]+(?:-[a-z0-9]+)*\z/
  MAX_ALLOWED_SENDERS = 200
  ALLOWED_SENDER = /\A(?:[^@\s]+@|@)[a-z0-9.-]+\.[a-z]{2,}\z/i

  belongs_to :project
  belongs_to :created_by, class_name: "User", optional: true
  has_many :trigger_bindings, dependent: :nullify
  has_many :email_messages, dependent: :delete_all

  enumerize :sender_policy, in: %i[anyone members list], default: :anyone, predicates: { prefix: true }

  validates :local_part, presence: true, uniqueness: true, length: { maximum: PREFIX_MAX + RANDOM_LENGTH + 1 },
                         format: { with: LOCAL_PART }
  validates :sender_name, length: { maximum: 100 }
  validate :allowed_senders_well_formed

  before_validation :normalize_allowed_senders
  before_validation :assign_local_part, on: :create

  attr_writer :address_prefix

  def self.find_by_address(address)
    local, domain = address.to_s.strip.downcase.split("@", 2)
    return nil if local.blank? || domain != EmailTriggers::Config.domain

    find_by(local_part: local.split("+", 2).first)
  end

  # The part after `+`, which routes nothing and is handed to filters as `email.tag`.
  def self.tag_of(address)
    local = address.to_s.strip.downcase.split("@", 2).first.to_s
    local.include?("+") ? local.split("+", 2).last.presence : nil
  end

  def self.prefix_from(text)
    text.to_s.downcase.gsub(/[^a-z0-9]+/, "-").gsub(/\A-+|-+\z/, "")[0, PREFIX_MAX].to_s.sub(/-+\z/, "")
  end

  def address
    "#{local_part}@#{EmailTriggers::Config.domain}"
  end

  def prefix
    local_part.to_s.sub(/-?[a-z2-7]{#{RANDOM_LENGTH}}\z/o, "")
  end

  def rotate_address!
    update!(local_part: self.class.generate_local_part(prefix))
  end

  def replies_paused?
    replies_paused_at.present?
  end

  def pause_replies!(reason)
    return if replies_paused?

    update!(replies_paused_at: Time.current, replies_paused_reason: reason)
  end

  def resume_replies!
    update!(replies_paused_at: nil, replies_paused_reason: nil)
  end

  # Does the sender policy let `sender` (an EmailTriggers::Sender) start a run?
  def accepts?(sender)
    return true if sender_policy_anyone?
    return false unless sender.authenticated?

    case sender_policy.to_s
    when "members" then project_member_address?(sender.address)
    when "list" then listed?(sender.address)
    else false
    end
  end

  def self.generate_local_part(prefix)
    random = Array.new(RANDOM_LENGTH) { RANDOM_ALPHABET[SecureRandom.random_number(RANDOM_ALPHABET.size)] }.join
    [ prefix_from(prefix).presence, random ].compact.join("-")
  end

  private

  def assign_local_part
    return if local_part.present?

    self.local_part = loop do
      candidate = self.class.generate_local_part(@address_prefix)
      break candidate unless self.class.exists?(local_part: candidate)
    end
  end

  def listed?(address)
    address = address.to_s.downcase
    domain = address.split("@", 2).last.to_s
    Array(allowed_senders).any? do |entry|
      entry.start_with?("@") ? entry.delete_prefix("@") == domain : entry == address
    end
  end

  def project_member_address?(address)
    User.authenticatable.where("LOWER(users.email) = ?", address.to_s.downcase).any? { |user| project.accessible_by?(user) }
  end

  def normalize_allowed_senders
    self.allowed_senders = Array(allowed_senders).map { |entry| entry.to_s.strip.downcase }.compact_blank.uniq
  end

  def allowed_senders_well_formed
    entries = Array(allowed_senders)
    errors.add(:allowed_senders, "can list at most #{MAX_ALLOWED_SENDERS} addresses and domains") if entries.size > MAX_ALLOWED_SENDERS
    bad = entries.reject { |entry| entry.match?(ALLOWED_SENDER) }
    errors.add(:allowed_senders, "must be addresses or @domains: #{bad.first(3).join(', ')}") if bad.any?
    errors.add(:allowed_senders, "can't be empty when only listed senders may write") if sender_policy_list? && entries.empty?
  end
end
