# frozen_string_literal: true

Sequel.migration do
  change do
    create_table(:extinction_archives) do
      primary_key :id
      String :scope, null: false
      String :archived_at, null: false
      String :snapshot, text: true, null: false
      index %i[scope id]
    end
  end
end
