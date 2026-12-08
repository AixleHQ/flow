# frozen_string_literal: true

# Partners who bring workspaces and work inside them (docs/design/agency-partners.md).
# Hosted product only: a self-hosted or AWS-container installation meters nothing for us.
module Agencies
  module_function

  def enabled?
    Deployment.saas? && Feature.enabled?(:agencies)
  end
end
