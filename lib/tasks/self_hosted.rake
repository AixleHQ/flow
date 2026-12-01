# frozen_string_literal: true

namespace :self_hosted do
  desc "Create the first company and admin from FLOW_ADMIN_EMAIL / FLOW_ADMIN_PASSWORD (no-op once any user exists)"
  task bootstrap: :environment do
    result = SelfHosted::Bootstrap.call(email: ENV.fetch("FLOW_ADMIN_EMAIL", "admin@flow.local"),
                                        password: ENV["FLOW_ADMIN_PASSWORD"])
    if !result.created
      puts "Self-hosted bootstrap: users exist, nothing to do"
    elsif result.password
      puts "Self-hosted bootstrap: sign in as #{result.email} with password #{result.password} (shown once)"
    else
      puts "Self-hosted bootstrap: sign in as #{result.email} with FLOW_ADMIN_PASSWORD"
    end
  end
end
