# frozen_string_literal: true

# Demo users with a known password belong on a laptop, not in any deployed
# environment — staging included.
unless Rails.env.local?
  puts "Skipping all seed data creation in #{Rails.env}"
  return
end

# The stack logs to stdout at debug level (RAILS_LOG_TO_STDOUT), and the SQL of the
# thousands of rows below would bury the sign-in details printed at the end.
Rails.logger.level = :info

# Deployment-scoped auth providers (AD-4). Idempotent, and the same call the
# backfill migration makes in production, so a freshly seeded dev database and a
# migrated production database offer exactly the same sign-in methods.
puts "Ensuring deployment auth providers..."
Auth::DeploymentProviders.ensure_all!

# Create super admin user (platform-level admin)
puts "Creating super admin user..."
super_admin_email = Settings.admin.email
super_admin_password = Settings.admin.password

User.find_or_create_by!(email: super_admin_email) do |user|
  user.name = "Super Admin"
  user.password = super_admin_password
  user.password_confirmation = super_admin_password
  user.super_admin = true # Platform-level admin, no company membership
  user.state = :active
end

# Platform tools are code-defined (InternalTools::* `tool do` blocks) and
# reconciled into shadow rows — see Tools::Reconciler.
puts "Reconciling platform tools..."
Tools::Reconciler.run!

seed_company_slug = ENV.fetch("SEED_COMPANY_SLUG", "demo")
seed_company_name = ENV.fetch("SEED_COMPANY_NAME", "Demo Company")
seed_company_email_domain = ENV.fetch("SEED_COMPANY_EMAIL_DOMAIN", "example.com")

puts "Creating test company..."
test_company = Company.find_or_create_by!(slug: seed_company_slug) do |company|
  company.name = seed_company_name
  company.email_domain = seed_company_email_domain
  company.state = :active
  company.auto_accept_users = true
  company.settings = {
    billing: { enabled: false },
    features: { workflows: true, sessions: true }
  }
end

puts "Test company created: #{test_company.name} (#{test_company.email_domain})"

# Second company with a different domain — demo for multi-company membership
puts "Creating client company..."
client_company = Company.find_or_create_by!(slug: "client-co") do |company|
  company.name = "Client Co"
  company.email_domain = "client-co.example"
  company.state = :active
  company.auto_accept_users = false
end
puts "Client company created: #{client_company.name} (#{client_company.email_domain})"

# Onboarding lives on the MEMBERSHIP (per company: own role, own agents, own
# separately-billed credential), so seeding a "ready to use" user means seeding a
# completed membership, not user columns.
ensure_membership = lambda do |user, company, role, position: :engineering, language: "en", onboarded: true|
  CompanyMembership.find_or_create_by!(user: user, company: company) do |membership|
    membership.role = role
    membership.state = :active
    membership.accepted_at = Time.current
    membership.position = position
    membership.preferred_agent_language = language
    if onboarded
      membership.onboarding_state = "completed"
      membership.onboarding_completed_at = Time.current
    end
  end
end

puts "Creating test users..."
test_password = Settings.admin.password
seed_company_admin_email = ENV.fetch("SEED_COMPANY_ADMIN_EMAIL", "admin@#{seed_company_email_domain}")

company_admin = User.find_or_create_by!(email: seed_company_admin_email) do |user|
  user.name = "Company Admin"
  user.password = test_password
  user.password_confirmation = test_password
  user.state = :active
end
ensure_membership.call(company_admin, test_company, :admin, position: :product)
puts "User created: #{company_admin.email} (company admin)"

# Company users with onboarding completed
john = User.find_or_create_by!(email: "john@#{seed_company_email_domain}") do |user|
  user.name = "John"
  user.password = test_password
  user.password_confirmation = test_password
  user.state = :active
end
ensure_membership.call(john, test_company, :employee, position: :engineering)
# Dual-membership demo: John is also a viewer in Client Co
ensure_membership.call(john, client_company, :viewer, position: :engineering)
puts "User created: #{john.email} (also viewer in #{client_company.name})"

joane = User.find_or_create_by!(email: "joane@#{seed_company_email_domain}") do |user|
  user.name = "Joane"
  user.password = test_password
  user.password_confirmation = test_password
  user.state = :active
end
ensure_membership.call(joane, test_company, :employee, position: :engineering, language: "ru")
puts "User created: #{joane.email}"

ivan = User.find_or_create_by!(email: "ivan@#{seed_company_email_domain}") do |user|
  user.name = "Ivan"
  user.password = test_password
  user.password_confirmation = test_password
  user.state = :active
end
ensure_membership.call(ivan, test_company, :employee, position: :qa)
puts "User created: #{ivan.email}"

# Create agent credentials for test users
puts "Creating test agent credentials..."
AgentCredential.find_or_create_by!(user: john, company: test_company, agent_type: "claude_code") do |cred|
  cred.config_data = { "test" => "data" }
end
AgentCredential.find_or_create_by!(user: john, company: test_company, agent_type: "cursor_cli") do |cred|
  cred.config_data = { "test" => "data" }
end
AgentCredential.find_or_create_by!(user: joane, company: test_company, agent_type: "codex") do |cred|
  cred.config_data = { "test" => "data" }
end
AgentCredential.find_or_create_by!(user: ivan, company: test_company, agent_type: "claude_code") do |cred|
  cred.config_data = { "test" => "data" }
end
puts "Agent credentials created"

puts "Creating test projects..."

# Project 1: Demo Alpha - owned by John
primary_project = Project.find_or_create_by!(company: test_company, slug: "demo-alpha") do |project|
  project.name = "Demo Alpha"
  project.description = "Primary demo project for onboarding"
  project.state = :active
  project.owner = john
  project.settings = {
    linear_team_id: nil,
    github_repo: "demo/demo-alpha"
  }
end

# Add collaborators
primary_project.add_collaborator(joane)
primary_project.add_collaborator(ivan)

puts "Project created: #{primary_project.name} (owner: #{primary_project.owner.name}, collaborators: #{primary_project.collaborators.count})"

# Project 2: Demo Beta - owned by Joane
research_project = Project.find_or_create_by!(company: test_company, slug: "demo-beta") do |project|
  project.name = "Demo Beta"
  project.description = "Secondary demo project for experimentation"
  project.state = :active
  project.owner = joane
  project.settings = {}
end

research_project.add_collaborator(ivan)

puts "Project created: #{research_project.name} (owner: #{research_project.owner.name}, collaborators: #{research_project.collaborators.count})"

# Agents are seeded per-workflow in db/seeds/ files

# ===========================================================================
# Board demo data
# ===========================================================================
puts "Creating board demo data..."

board_columns_data = [
  { name: "Backlog", purpose: "Planned work and ideas" },
  { name: "In Progress", purpose: "Tasks currently in delivery" },
  { name: "Done", purpose: "Completed tasks" }
]

demo_board = primary_project.boards.first ||
             Board.create_from_columns(project: primary_project, columns: board_columns_data)

board_columns_data.each do |column_data|
  column = primary_project.board_columns.named(column_data[:name]).first ||
           Boards::Columns.create!(board: demo_board, name: column_data[:name])
  column.update!(purpose: column_data[:purpose])
  demo_board.place!(column)
end

backlog_column = primary_project.board_columns.named("Backlog").first!
demo_task = primary_project.board_tasks.find_or_initialize_by(title: "Set up project workflows")
demo_task.update!(
  board_column: backlog_column,
  assignee: john,
  task_type: :story,
  priority: :medium,
  description: "Initial workflow setup task created by seeds",
  tags: [ "seed", "demo" ]
)

puts "Board seeded: #{demo_board.label} (#{demo_board.board_columns.count} columns, #{primary_project.board_tasks.count} tasks)"

# NOTE: Company-scoped demo seeds (Context7 MCP server, Semgrep tool, Code Report
# agent/workflow) were removed along with the company-level entity screens —
# these resources now live at the project level. System-scoped platform tools are
# still reconciled above via Tools::Reconciler.

# The worker mirrors the template catalog hourly, so a fresh install would show no
# templates for up to an hour. Best effort: a failure here (no network, GitHub's
# anonymous rate limit) leaves it to the worker rather than failing the setup.
if Rails.env.development? && !CatalogTemplate.exists?
  begin
    puts "Template catalog synced: #{Templates::CatalogSync.call}"
  rescue StandardError => e
    puts "Template catalog not synced (#{e.message}); the worker syncs it within the hour."
  end
end

puts "Seed data created successfully!"
puts ""
puts "========== QUICK START =========="
puts "App URL: http://localhost:4000"
puts "Super admin: #{super_admin_email}"
puts "Company admin: #{company_admin.email}"
puts "Demo users: #{john.email}, #{joane.email}, #{ivan.email}"
puts "Password for all seeded users: #{test_password}"
puts "================================="
