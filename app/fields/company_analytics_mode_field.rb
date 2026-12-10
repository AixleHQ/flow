# frozen_string_literal: true

# Company#analytics_mode, with the labels and the warning an operator needs:
# it is changed only when the customer asks.
class CompanyAnalyticsModeField < Administrate::Field::Base
  LABELS = {
    "on" => "On",
    "recordings_off" => "Recordings off",
    "off" => "Off"
  }.freeze

  def modes = Company::ANALYTICS_MODES.map { |mode| [ LABELS.fetch(mode), mode ] }

  def label = LABELS.fetch(data.to_s, data.to_s)
end
