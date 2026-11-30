# frozen_string_literal: true

module Admin
  # Pages that show a customer's stored files. Their file fields link to
  # `download` (app/views/fields/shrine/_show.html.erb) rather than to storage, so
  # opening a file is in the operator trail; the storage link it hands out lasts
  # minutes, not the day the app's own links do.
  module FileDownloads
    extend ActiveSupport::Concern

    LINK_LIFETIME = 5.minutes

    included do
      self.reads_recorded = true
    end

    def download
      name = stored_files.find { it == params[:file] }
      file = requested_resource.public_send(name) if name
      raise ActiveRecord::RecordNotFound, "No #{params[:file].to_s.inspect} file here" unless file

      redirect_to file.url(expires_in: LINK_LIFETIME.to_i), allow_other_host: true
    end

    private

    def stored_files
      dashboard.attribute_types.filter_map do |name, type|
        name.to_s if (type.try(:deferred_class) || type) <= Administrate::Field::Shrine
      end
    end
  end
end
