# frozen_string_literal: true

# SitePrism page object for a project page's screen (Projects/Pages/PageScreen).
class PageScreenPage < SitePrism::Page
  set_url "/company/{company_slug}/projects/{project_id}/pages/{page_id}"

  element :document_picker, :field, "Show", enable_aria_label: true
end
