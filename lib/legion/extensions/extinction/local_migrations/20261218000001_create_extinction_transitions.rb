# frozen_string_literal: true

Sequel.migration do
  change do
    create_table(:extinction_transitions) do
      primary_key :id
      String :scope, null: false
      Integer :previous_level, null: false
      Integer :current_level, null: false
      String :authority, null: false
      String :reason, text: true, null: false
      String :occurred_at, null: false
      index %i[scope id]
    end
  end
end
