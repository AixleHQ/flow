# frozen_string_literal: true

module PaginationConcern
  extend ActiveSupport::Concern

  DEFAULT_PER_PAGE = 20
  MAX_PER_PAGE = 100
  # PostgreSQL refuses an offset that does not fit a bigint.
  MAX_OFFSET = (2**63) - 1

  included do
    # Pagy 43 renamed the controller mixin Pagy::Backend -> Pagy::Method and
    # folded the old `pagy/extras/overflow` behaviour (empty page on overflow)
    # into the core as the default (it only raises with `raise_range_error: true`).
    include Pagy::Method
  end

  # JSON API pagination: returns [pagy, records]
  def paginate(relation, limit: per_page)
    pagy(relation, limit: limit)
  end

  # Inertia infinite scroll: returns an InertiaRails.scroll prop.
  # Reads params[:per_page] automatically; override with limit: kwarg.
  def inertia_scroll(scope, limit: per_page, &block)
    pagy_obj, records = pagy(scope, limit: limit)
    InertiaRails.scroll(pagy_obj) { block ? block.call(records) : records }
  end

  def per_page
    per = (params[:per_page] || DEFAULT_PER_PAGE).to_i
    per.clamp(1, MAX_PER_PAGE)
  end

  # The `limit` / `offset` window of a list a client reads from any position (the board's
  # columns): `[limit, offset]`. A `limit` that is absent, not a number or below 1 is a full
  # page, a larger one is cut to MAX_PER_PAGE; a bad `offset` is 0.
  def page_window
    requested = Integer(params[:limit].to_s, 10, exception: false)
    offset = Integer(params[:offset].to_s, 10, exception: false)
    [ requested&.positive? ? [ requested, MAX_PER_PAGE ].min : MAX_PER_PAGE, offset&.between?(0, MAX_OFFSET) ? offset : 0 ]
  end
end
