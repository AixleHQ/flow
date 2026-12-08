# frozen_string_literal: true

# One immutable snapshot of a page's content: a folder with `index.html`, stored
# file by file under the page's prefix (what `pages` serves) and as one bundle
# (what a session's workspace is filled from).
class PageVersion < ApplicationRecord
  extend Enumerize

  MAX_BYTES = 20.megabytes
  MAX_FILES = 500

  belongs_to :page, inverse_of: :versions
  belongs_to :created_by_session, class_name: "TerminalSession", optional: true

  enumerize :source, in: %i[publish reply create manual]

  validates :number, presence: true, numericality: { only_integer: true, greater_than: 0 }
  validates :manifest, presence: true

  def prefix
    "#{page.storage_prefix}/v/#{number}"
  end

  def file_key(path)
    "#{prefix}/#{path}"
  end

  def bundle_key
    "#{page.storage_prefix}/bundles/#{number}.tar.gz"
  end
end
