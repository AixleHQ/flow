# frozen_string_literal: true

# Tells a page's owner what changed on its own (docs/design/interactive-pages.md §6.5):
# a page paused after its agent failed twice, and chat turned on by a workflow step.
class PageMailer < ApplicationMailer
  def paused(page_id)
    load_page(page_id)
    return if @page.nil?

    @heading = "Page \"#{@page.title}\" was paused"
    @body = "Its agent's session failed twice in a row, so the page stopped answering. Its content stays readable. " \
            "Check the page agent's last session, then turn the page back on in its settings."
    mail(to: @page.owner.email, subject: @heading) { |format| render_both(format) }
  end

  def chat_enabled(page_id, step_id)
    load_page(page_id)
    step = Step.find_by(id: step_id)
    return if @page.nil? || step.nil?

    @heading = "Chat turned on for page \"#{@page.title}\""
    @body = "The workflow step \"#{step.name}\" turned chat on. #{@page.audience.upcase_first} can now talk " \
            "to an agent with that step's setup, running as you. Turn chat off, or point the page at another step, in " \
            "the page's settings."
    mail(to: @page.owner.email, subject: @heading) { |format| render_both(format) }
  end

  private

  def render_both(format)
    format.text { render "notice" }
    format.html { render "notice" }
  end

  def load_page(page_id)
    @page = Page.find_by(id: page_id)
    return @page = nil if @page&.owner.nil?

    company = @page.project.company
    @page_url = company_project_page_url(@page.project_id, @page.id, host: Settings.domain, protocol: Settings.protocol,
                                                                     company_slug: company.slug)
  end
end
