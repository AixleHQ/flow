# frozen_string_literal: true

# Search engines index only the pages that opt in
# (Web::ApplicationController#allow_search_indexing). The landing page would
# otherwise compete in search with aixle.com, the site that sells the product,
# and an installation other than ours is a private tool.
#
# noindex alone, without nofollow: links from these pages to aixle.com and
# GitHub still count. robots.txt must not disallow them, or a crawler never
# fetches a page and so never sees the header.
Rails.application.config.action_dispatch.default_headers.merge!("X-Robots-Tag" => "noindex")
