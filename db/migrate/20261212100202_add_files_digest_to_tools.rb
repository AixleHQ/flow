# frozen_string_literal: true

# files_digest pins a custom tool's files the way definition_digest pins its
# definition; serving fails closed when either no longer matches.
class AddFilesDigestToTools < ActiveRecord::Migration[8.1]
  def change
    add_column :tools, :files_digest, :string
  end
end
