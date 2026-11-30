# frozen_string_literal: true

namespace :admin do
  desc "Set up a super admin's authentication codes and print them once: EMAIL=operator@example.com. " \
       "For an operator nobody can set them up for in /admin, such as the first one of an installation."
  task totp: :environment do
    email = ENV["EMAIL"].to_s.strip
    abort "[admin:totp] pass EMAIL=<the super admin's address>" if email.empty?

    user = User.find_by(email: email)
    abort "[admin:totp] no user with the address #{email}" if user.nil?

    uri = Auth::OperatorTotp.provision!(user)
    puts RQRCode::QRCode.new(uri).as_ansi
    puts "[admin:totp] scan the QR code above, or add this to the authenticator app by hand:"
    puts uri
  rescue Auth::OperatorTotp::NotAnOperator => e
    abort "[admin:totp] #{e.message}: only a super admin's codes are set up this way"
  end
end
