# frozen_string_literal: true

module EmailTriggers
  # The HTML part of a reply, from the Markdown the agent wrote
  # (docs/design/email-triggers.md §8.1). The agent has read mail from outside the
  # project, so nothing it writes reaches the message as HTML: raw tags are shown as
  # text, only web and mail links stay links, and an image becomes a link, so
  # opening the reply loads nothing.
  module ReplyHtml
    # Passing any of a group's options switches the gem's defaults for that group off.
    OPTIONS = {
      render: { escape: true, unsafe: false, hardbreaks: true },
      extension: { table: true, autolink: true, strikethrough: false, tasklist: false, shortcodes: false, header_ids: nil }
    }.freeze
    PLUGINS = { syntax_highlighter: nil }.freeze
    LINK = %r{\A(?:https?://|mailto:)}i

    # Inline, because mail programs drop or rewrite a <style> block.
    FONT = "font-family:-apple-system,'Segoe UI',Helvetica,Arial,sans-serif"
    MONO = "font-family:Consolas,Menlo,monospace;font-size:13px"
    STYLES = {
      "h1" => "font-size:20px;line-height:1.3;margin:20px 0 8px",
      "h2" => "font-size:17px;line-height:1.3;margin:18px 0 8px",
      "h3" => "font-size:15px;line-height:1.3;margin:16px 0 6px",
      "h4, h5, h6" => "font-size:14px;line-height:1.3;margin:14px 0 6px",
      "p" => "margin:0 0 12px",
      "ul, ol" => "margin:0 0 12px;padding-left:24px",
      "li" => "margin:0 0 4px",
      "blockquote" => "margin:0 0 12px;padding-left:12px;border-left:3px solid #cccccc",
      "table" => "border-collapse:collapse;margin:0 0 12px",
      "th, td" => "border:1px solid #cccccc;padding:6px 10px;vertical-align:top",
      "code" => MONO,
      "pre" => "#{MONO};white-space:pre-wrap;border:1px solid #cccccc;padding:10px;margin:0 0 12px",
      "hr" => "border:0;border-top:1px solid #cccccc;margin:16px 0"
    }.freeze

    module_function

    def render(markdown)
      body = Nokogiri::HTML5.fragment(Commonmarker.to_html(markdown.to_s, options: OPTIONS, plugins: PLUGINS))
      body.css("img").each { |image| image.replace(link_to_image(image)) }
      body.css("a").each { |link| link.replace(link.children) unless link["href"].to_s.match?(LINK) }
      STYLES.each { |selector, style| body.css(selector).each { |node| node["style"] = style } }
      <<~HTML
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"></head>
        <body><div style="#{FONT};font-size:14px;line-height:1.5">#{body.to_html}</div></body></html>
      HTML
    end

    def link_to_image(image)
      label = image["alt"].presence || image["src"].to_s
      # A linked image is already inside a link, and links do not nest.
      return Nokogiri::XML::Text.new(label, image.document) if image.ancestors("a").any?

      Nokogiri::XML::Node.new("a", image.document).tap do |link|
        link["href"] = image["src"].to_s
        link.content = label
      end
    end
  end
end
