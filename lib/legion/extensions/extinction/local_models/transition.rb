# frozen_string_literal: true

require 'legion/data/local'
require 'legion/data/helper'

module Legion
  module Data
    module Model
      module Local
        module Extinction
          extend Legion::Data::Helper

          class Transition < Sequel::Model(local_data_connection).Model(:extinction_transitions)
            include Legion::Logging::Helper
            extend Legion::Data::Model::Local

            def self.latest(database:, scope:, **)
              on(database: database).where(scope: scope).reverse_order(:id).select(:id, *level_fields).first
            end

            def self.history(database:, scope:, **)
              on(database: database).where(scope: scope).order(:id).select(*level_fields, :occurred_at, :reason).all
            end

            def self.trim!(database:, scope:, limit:, **)
              records = on(database: database).where(scope: scope)
              threshold = records.reverse_order(:id).offset(limit).get(:id)
              records.where { id <= threshold }.delete if threshold
            end

            # Preserve raw SQLite integers so corrupted levels cannot become zero.
            def self.level_fields
              [Sequel.lit('+previous_level').as(:previous_level), Sequel.lit('+current_level').as(:current_level), :authority]
            end
            private_class_method :level_fields
          end
        end
      end
    end
  end
end
