# frozen_string_literal: true

# The `features` shared prop: every flag config/feature_flags.yml declares
# `client: true`, as the current company resolves it, and nothing else. On a
# project page the project is passed too, so a project-scoped flag answers for it.
#
#   FeaturesResource.new(current_company).to_h   # nil company: an anonymous page
#   FeaturesResource.new(company, params: { project: project }).to_h
#
# One class produces both the payload and the generated `Features` type that
# useFeatureFlag takes: declaring a client flag is the only step, and there is no
# frontend list to keep in sync.
class FeaturesResource < ApplicationResource
  FeatureFlags.registry.definitions.select(&:client?).each do |definition|
    typelize :boolean
    attribute(definition.key) { |company| FeatureFlags.client_value(definition, company: company, project: params[:project]) }
  end
end
