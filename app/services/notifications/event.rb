# frozen_string_literal: true

module Notifications
  # What happened, as the fan-out job reloads it: records by id, plus the ids and labels the
  # publisher knew at the time (`data`).
  Event = Struct.new(:kind, :subject, :actor, :project, :company, :data, keyword_init: true) do
    def self.load(payload)
      payload = payload.with_indifferent_access
      subject = payload[:subject_type]&.safe_constantize&.find_by(id: payload[:subject_id])
      return nil if payload[:subject_type].present? && subject.nil?

      project = Project.find_by(id: payload[:project_id]) if payload[:project_id]
      company = Company.find_by(id: payload[:company_id])
      return nil if company.nil? || (payload[:project_id] && project.nil?)

      new(kind: payload[:kind], subject: subject, actor: User.find_by(id: payload[:actor_id]),
          project: project, company: company, data: (payload[:data] || {}).with_indifferent_access)
    end

    def actor_id = actor&.id
  end
end
