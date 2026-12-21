# frozen_string_literal: true

require 'digest/sha2'
require 'legion/logging'
require 'legion/data/helper'
require 'legion/json'
require 'legion/json/helper'
require 'legion/extensions/extinction/local_models'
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
          DEFENSE_MODEL = 'legion/extensions/agentic/defense/extinction/local_models/state'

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
            # Registration alone does not guarantee migration. Check the live
            # installation, including when auto-migration has been disabled.
            db = database
            transitions = Legion::Data::Model::Local::Extinction::Transition.on(database: db).columns!
            archives = Legion::Data::Model::Local::Extinction::Archive.on(database: db).columns!
            (%i[id scope previous_level current_level authority reason occurred_at] - transitions).empty? &&
              (%i[id scope archived_at snapshot] - archives).empty?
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
            db = database
            Legion::Data::Model::Local::Extinction::Transition.history(database: db, scope: @scope).map do |row|
              level = checked_level(row)
              previous = row.fetch(:previous_level)
              { action: level > previous ? :escalate : :deescalate, from: previous, to: level,
                authority: row.fetch(:authority).to_sym, reason: row.fetch(:reason), at: row.fetch(:occurred_at) }
            end
          end

          def archive!(record:, **)
            unless Legion::Data::Local.registered_migrations.key?(:extinction_protocol) || prepare!
              raise Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable,
                    'missing archive schema'
            end

            db = database
            saved = Legion::Data::Model::Local::Extinction::Archive.on(database: db).returning(:id).insert(
              scope: @scope, archived_at: record.fetch(:archived_at), snapshot: json_dump(record.except(:agent_id))
            )
            raise Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable, 'archive not recorded' unless saved.one?
          end

          def change!(limit:, **)
            unless Legion::Extensions::Extinction::Helpers::Levels.valid_history?(limit: limit)
              raise Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable, 'invalid containment history limit'
            end

            unless Legion::Data::Local.registered_migrations.key?(:extinction_protocol) || prepare!
              raise Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable,
                    'missing extinction schema'
            end

            db = database
            db.transaction(mode: :immediate, savepoint: true) do
              previous = latest(db, @scope)
              outcome = yield previous.fetch(:level)
              next outcome unless outcome[:success]

              row = outcome.fetch(:transition)
              Legion::Data::Model::Local::Extinction::Transition.on(database: db).insert(
                scope: @scope, previous_level: row[:from], current_level: row[:to],
                authority: row[:authority].to_s, reason: row[:reason].to_s, occurred_at: row[:at]
              )
              persisted = latest(db, @scope)
              unless persisted[:revision] > previous[:revision] && persisted[:level] == row[:to]
                raise Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable, 'containment transition not recorded'
              end

              Legion::Data::Model::Local::Extinction::Transition.trim!(database: db, scope: @scope, limit: limit)
              outcome
            end
          end

          private

          def database
            raise Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable, 'local extinction store offline' unless local_data_connected?

            local_data_connection || raise(Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable, 'missing local extinction database')
          end

          def latest(db, key)
            row = Legion::Data::Model::Local::Extinction::Transition.latest(database: db, scope: key)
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
            unless [previous, level].all? { |value| Legion::Extensions::Extinction::Helpers::Levels.valid_level?(level: value) }
              raise Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable, 'invalid extinction level'
            end
            if previous == level || !Legion::Extensions::Extinction::Helpers::Levels.reversible?(level: previous)
              raise Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable, 'invalid extinction transition'
            end

            required = Legion::Extensions::Extinction::Helpers::Levels.required_authority(level: [previous, level].max)
            raise Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable, 'invalid extinction authority' unless row[:authority] == required.to_s

            level
          end

          # Defense is optional. Its model needs the table at first load, while
          # a persisted stop can outlive this process's migration registrations.
          # Consult schema metadata before requiring it. A migration marker
          # without the table indicates a damaged installation.
          def defense_schema?(db)
            tables = db.tables
            return true if tables.include?(:extinction_state)
            return false unless tables.include?(:schema_migrations_extinction)

            raise Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable, 'missing defense protocol state'
          end

          def defense_policy(db)
            return { level: 0, revision: 0 } unless defense_schema?(db)

            require DEFENSE_MODEL
            rows = Legion::Data::Model::Local::Extinction::State.current_rows(database: db)
            return { level: 0, revision: 0 } if rows.empty?

            row = rows.first
            level = row[:current_level]
            valid = rows.one? && row[:id].eql?(1) && Legion::Extensions::Extinction::Helpers::Levels.valid_level?(level: level) &&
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
          rescue LoadError => e
            raise unless e.path == DEFENSE_MODEL

            raise Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable, 'missing defense protocol model'
          end
        end
      end
    end
  end
end
