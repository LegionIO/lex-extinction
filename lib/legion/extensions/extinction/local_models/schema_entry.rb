# frozen_string_literal: true

require 'legion/data/local'
require 'legion/data/helper'

module Legion
  module Data
    module Model
      module Local
        module Extinction
          extend Legion::Data::Helper

          # SQLite exposes object kinds and the owning schema through table_list.
          # Use the function form so a same-named table cannot substitute for it.
          class SchemaEntry < Sequel::Model(local_data_connection).Model(Sequel.function(:pragma_table_list).as(:catalog))
            include Legion::Logging::Helper
            extend Legion::Data::Model::Local

            DEFENSE_NAMES = %w[extinction_state schema_migrations_extinction].freeze

            def self.defense_state?(database:, **)
              # SQLite resolves identifiers case-insensitively for ASCII only.
              matches = on(database: database).where(Sequel.lit('name COLLATE NOCASE') => DEFENSE_NAMES)
              raise Sequel::Error, 'unexpected or shadowed Defense schema object' unless matches.exclude(schema: 'main', type: 'table').empty?

              names = matches.where(schema: 'main', type: 'table').select_map(:name)
              return false if names.empty?
              return true if names.any? { |name| name.downcase(:ascii) == 'extinction_state' }

              raise Sequel::Error, 'missing Defense state after migration'
            end
          end
        end
      end
    end
  end
end
