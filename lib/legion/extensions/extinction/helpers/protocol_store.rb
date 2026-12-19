# frozen_string_literal: true

require 'digest/sha2'
require 'legion/logging'
require 'legion/data/local'
require 'legion/data/helper'
require 'legion/json'
require 'legion/json/helper'
require 'legion/extensions/extinction/helpers/levels'
require 'legion/extensions/extinction/settings'

module Legion
  module Extensions
    module Extinction
      module Helpers
        # The installation and each named agent have independent transition logs.
        # Only an installation-wide transition can relax an installation-wide stop.
        class ProtocolStore
          include Legion::Data::Helper
          include Legion::JSON::Helper

          class Unavailable < IOError; end

          GLOBAL = 'installation'

          def self.valid_agent?(agent_id:, **)
            agent_id.is_a?(String) && agent_id.bytesize.between?(1, 512) && agent_id.valid_encoding? &&
              (agent_id.encoding == Encoding::UTF_8 || agent_id.ascii_only?) &&
              !agent_id.strip.empty? && !%w[default anonymous unknown].include?(agent_id.downcase.strip)
          end

          def initialize(agent_id: nil, **)
            if !agent_id.nil? && !self.class.valid_agent?(agent_id: agent_id)
              raise Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable,
                    'invalid extinction scope'
            end

            @scope = agent_id.nil? ? GLOBAL : Digest::SHA256.hexdigest(agent_id)
          end

          def prepare!(**)
            return false unless local_data_connected?

            Legion::Data::Local.register_migrations(name: :extinction_protocol, path: File.expand_path('../local_migrations', __dir__))
            db = database
            db.table_exists?(:extinction_transitions) && db.table_exists?(:extinction_archives)
          end

          def effective_policy(**)
            db = database
            db.transaction do
              selections = [latest(db, @scope), latest(db, GLOBAL), defense_policy(db)]
              sequence = selections.sum { |entry| entry.fetch(:revision) }
              stamp = Digest::SHA256.hexdigest(json_dump([@scope, selections]))
              revision = format('%<sequence>020d-%<stamp>s', sequence: sequence, stamp: stamp)
              { level: selections.map { |entry| entry.fetch(:level) }.max, revision: revision }
            end
          end

          def history(**)
            entries(database).order(:id).select(*level_fields, :occurred_at, :reason).map do |row|
              level = checked_level(row)
              previous = row.fetch(:previous_level)
              { action: level > previous ? :escalate : :deescalate, from: previous, to: level,
                authority: row.fetch(:authority).to_sym, reason: row.fetch(:reason), at: row.fetch(:occurred_at) }
            end
          end

          def archive!(record:, **)
            db = database
            unless db.table_exists?(:extinction_archives) || prepare!
              raise Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable,
                    'missing archive schema'
            end

            db[:extinction_archives].insert(scope: @scope, archived_at: record.fetch(:archived_at),
                                            snapshot: json_dump(record.except(:agent_id)))
          end

          def change!(limit:, **)
            unless Legion::Extensions::Extinction::Settings.valid_history?(limit: limit)
              raise Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable, 'invalid containment history limit'
            end

            db = database
            unless db.table_exists?(:extinction_transitions) || prepare!
              raise Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable,
                    'missing extinction schema'
            end

            db.transaction(mode: :immediate, savepoint: true) do
              previous = latest(db, @scope)
              outcome = yield previous.fetch(:level)
              next outcome unless outcome[:success]

              row = outcome.fetch(:transition)
              entries(db).insert(scope: @scope, previous_level: row[:from], current_level: row[:to],
                                 authority: row[:authority].to_s, reason: row[:reason].to_s, occurred_at: row[:at])
              persisted = latest(db, @scope)
              unless persisted[:revision] > previous[:revision] && persisted[:level] == row[:to]
                raise Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable, 'containment transition not recorded'
              end

              trim(db, limit)
              outcome
            end
          end

          private

          def level_fields
            [Sequel.lit('+previous_level').as(:previous_level), Sequel.lit('+current_level').as(:current_level), :authority]
          end

          def database
            raise Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable, 'local extinction store offline' unless local_data_connected?

            local_data_connection || raise(Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable, 'missing local extinction database')
          end

          def entries(db, key = @scope)
            db[:extinction_transitions].where(scope: key)
          end

          def trim(db, limit)
            threshold = entries(db).reverse_order(:id).offset(limit).get(:id)
            entries(db).where { id <= threshold }.delete if threshold
          end

          def latest(db, key)
            row = entries(db, key).reverse_order(:id).select(:id, *level_fields).first
            return { level: 0, revision: 0 } unless row
            unless row[:id].is_a?(Integer) && row[:id].positive?
              raise Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable,
                    'invalid extinction revision'
            end

            { level: checked_level(row), revision: row[:id] }
          end

          def checked_level(row)
            previous = row[:previous_level]
            level = row[:current_level]
            unless [previous, level].all? { |value| Legion::Extensions::Extinction::Helpers::Levels.valid_level?(value) }
              raise Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable, 'invalid extinction level'
            end
            if previous == level || !Legion::Extensions::Extinction::Helpers::Levels.reversible?(previous)
              raise Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable, 'invalid extinction transition'
            end

            required = Legion::Extensions::Extinction::Helpers::Levels.required_authority([previous, level].max)
            raise Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable, 'invalid extinction authority' unless row[:authority] == required.to_s

            level
          end

          # Defense has always used a single, installation-wide SQLite row. Read
          # its raw integers so malformed boolean values cannot be coerced to false.
          def defense_policy(db)
            schema = db[:sqlite_master].where(name: %w[extinction_state schema_migrations_extinction]).to_hash(:name, :sql)
            return { level: 0, revision: 0 } if schema.empty?

            definition = schema['extinction_state']
            raise Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable, 'missing defense protocol state' unless definition

            rows = db[:extinction_state].select(:id, Sequel.lit('+current_level').as(:level),
                                                Sequel.lit('+active').as(:active), *defense_fields(definition)).limit(2).all
            return { level: 0, revision: 0 } if rows.empty?

            row = rows.first
            level = row[:level]
            valid = rows.one? && row[:id] == 1 && Legion::Extensions::Extinction::Helpers::Levels.valid_level?(level) &&
                    row[:active].eql?(level.positive? ? 1 : 0)
            raise Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable, 'invalid defense extinction state' unless valid

            revision = row.fetch(:revision, 0)
            unless revision.is_a?(Integer) && !revision.negative?
              raise Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable,
                    'invalid defense revision'
            end

            policy = { level: level, revision: revision }
            policy[:legacy] = Digest::SHA256.hexdigest(json_dump(row)) unless row.key?(:revision)
            policy
          end

          # Older Defense schemas predate the durable counter. Include their
          # existing change records in the fingerprint until migration.
          def defense_fields(definition)
            return [Sequel.lit('+revision').as(:revision)] if definition.match?(/\brevision\b/i)

            fields = []
            fields << :history if definition.match?(/\bhistory\b/i)
            fields << Sequel.lit('+updated_at').as(:updated_at) if definition.match?(/\bupdated_at\b/i)
            fields
          end
        end
      end
    end
  end
end
