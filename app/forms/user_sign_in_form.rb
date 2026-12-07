# frozen_string_literal: true

class UserSignInForm
  include ApplicationFormWithoutActiveRecord

  attribute :email, :string
  attribute :password, :string

  validates :email, :password, presence: true
  validate :check_authenticate, if: :email

  # `users` is the half of the table this door signs in: an address outside it is
  # refused exactly like one that does not exist.
  def initialize(attributes = {}, users:)
    @users = users
    super(attributes)
  end

  def email=(value)
    super(value.to_s.strip.presence)
  end

  # `authenticatable` leaves out suspended and soft-deleted accounts, matching
  # AuthConcern#current_user. Without it a deleted user authenticates, gets a
  # session, and then bounces in a redirect loop because current_user is nil.
  def user
    @user ||= @users.authenticatable.find_by(email: email)
  end

  def check_authenticate
    return unless wrong_email_or_password?

    errors.add(:email, :email_or_password_incorrect)
    errors.add(:password, :email_or_password_incorrect)
  end

  private

  def wrong_email_or_password?
    if user
      !user.authenticate(password)
    else
      # Run a dummy bcrypt comparison to equalize response timing regardless of
      # whether the email exists, preventing user enumeration via timing.
      BCrypt::Password.new("$2a$12$R9h/cIPz0gi.URNNX3kh2OPST9/PgBkqquzi.Ss7KIUgO2t0jWMUW").is_password?(password)
      true
    end
  end
end
