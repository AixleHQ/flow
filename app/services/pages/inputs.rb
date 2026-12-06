# frozen_string_literal: true

module Pages
  # The pages a session has as inputs (docs/design/interactive-pages.md §6.5), each with
  # read or edit access. Only live pages of the session's own project are attached.
  module Inputs
    module_function

    # @param access_by_page_id [Hash{Integer=>String}] page id => "read" or "edit"
    def attach!(session, access_by_page_id)
      return if session.project_id.nil?

      wanted = access_by_page_id.respond_to?(:to_unsafe_h) ? access_by_page_id.to_unsafe_h : access_by_page_id.to_h
      wanted = wanted.to_h { |id, access| [ id.to_i, access.to_s ] }
      pages = Page.live.where(project_id: session.project_id, id: wanted.keys).pluck(:id)
      session.session_pages.where.not(page_id: pages).delete_all
      pages.each do |page_id|
        access = wanted[page_id] == "edit" ? "edit" : "read"
        record = session.session_pages.find_or_initialize_by(page_id: page_id)
        record.update!(access: access)
      end
    end

    def for(session)
      session.session_pages.includes(:page).select { |input| input.page&.live? }
    end

    def editable?(session, page)
      session.session_pages.exists?(page_id: page.id, access: "edit")
    end

    def readable?(session, page)
      session.session_pages.exists?(page_id: page.id)
    end
  end
end
