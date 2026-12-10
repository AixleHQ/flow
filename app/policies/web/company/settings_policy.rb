# frozen_string_literal: true

module Web
  module Company
    class SettingsPolicy < Web::Company::ApplicationPolicy
      def show? = true
      def update? = admin?

      # Who may join on the strength of an address at the domain: the same
      # question as the rest of the Access tab.
      def manage_access? = owner?

      # A company owner sets how many sessions their own company may run, in
      # every deployment: raising it raises what they are charged for, so the
      # number costs them what it gives them. What they may never do is clear it
      # — see the controller — because a company with no limit is one nobody is
      # invoiced for, and that is ours to grant, not theirs to take.
      #
      # A company we carry pays nothing for its number, so raising it would cost
      # them nothing: there the number is ours alone. A company on the free trial
      # runs one worker (Billing::Trial) and chooses a number once it pays.
      def manage_capacity?
        company = context.company
        owner? && !company&.managed_by_aixle? && !(company && Billing::Trial.workers_fixed?(company))
      end
    end
  end
end
