# frozen_string_literal: true

require 'time'
require 'legion/extensions/extinction/helpers/protocol_store'
require 'legion/extensions/extinction/settings'

module Legion
  module Extensions
    module Extinction
      module Helpers
        class ProtocolState
          include Legion::Data::Helper
          include Legion::Settings::Helper

          MAX_HISTORY = Legion::Extensions::Extinction::Settings::MAX_HISTORY

          def initialize(agent_id: nil, **)
            @store = Legion::Extensions::Extinction::Helpers::ProtocolStore.new(agent_id: agent_id)
            # A standalone, unscoped client may still be used for local simulation.
            # No simulation is ever consulted by the GAIA containment gate.
            @simulation = [] if agent_id.nil? && standalone?
          end

          def current_level(**)
            history.last&.fetch(:to) || 0
          end

          def history(**)
            simulation? ? @simulation.map(&:dup) : @store.history
          end

          def escalate(level:, authority:, reason:, expected_simulation: nil, **)
            change(action: :escalate, level: level, authority: authority, reason: reason, expected_simulation: expected_simulation)
          end

          def deescalate(target_level:, authority:, reason:, **)
            change(action: :deescalate, level: target_level, authority: authority, reason: reason)
          end

          def to_h(**)
            entries = history
            level = entries.last&.fetch(:to) || 0
            {
              current_level: level,
              simulated:     !@simulation.nil?,
              level_name:    Legion::Extensions::Extinction::Helpers::Levels.level_info(level).fetch(:name),
              reversible:    Legion::Extensions::Extinction::Helpers::Levels.reversible?(level),
              history_count: entries.size,
              last_change:   entries.last
            }
          end

          private

          # The LegionIO host is optional. Only an unhosted client may simulate
          # before connecting, never a host that has lost its local database.
          def standalone?
            !local_data_connected? && !defined?(Legion::Extensions::Core)
          end

          def simulation?
            return false unless @simulation
            return true if standalone?

            raise Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable, 'cannot adopt an offline protocol' if @simulation.any?

            @simulation = nil
            false
          end

          def change(action:, level:, authority:, reason:, expected_simulation: nil)
            return { success: false, reason: :invalid_level } unless Legion::Extensions::Extinction::Helpers::Levels.valid_level?(level)

            # Standalone clients do not run the host's extension boot phase.
            configuration = Legion::Extensions::Extinction.default_settings.merge(settings)
            limit = configuration[:max_history]
            unless Legion::Extensions::Extinction::Settings.valid_history?(limit: limit)
              raise Legion::Extensions::Extinction::Helpers::ProtocolStore::Unavailable, 'invalid containment history limit'
            end

            result = update(limit: limit, expected_simulation: expected_simulation) do |previous|
              rejected = rejection(action, level, previous, authority)
              next rejected if rejected

              event = { action: action, from: previous, to: level, authority: authority,
                        reason: reason, at: Time.now.utc.iso8601 }
              { success: true, previous_level: previous, current_level: level, transition: event }
            end
            result.except(:transition)
          end

          def update(limit:, expected_simulation:, &)
            # Only the current store decides the mode. The preceding archive can
            # require a match but must never turn a simulation into a real stop.
            simulated = simulation?
            return { success: false, reason: :storage_unavailable } unless expected_simulation.nil? || simulated.equal?(expected_simulation)
            return @store.change!(limit: limit, &) unless simulated

            result = yield(@simulation.last&.fetch(:to) || 0)
            if result[:success]
              @simulation << result[:transition]
              @simulation.shift(@simulation.size - limit) if @simulation.size > limit
            end
            result.merge(simulated: true)
          end

          def rejection(action, level, previous, authority)
            return { success: false, reason: :invalid_escalation } if action == :escalate && level <= previous
            return { success: false, reason: :invalid_deescalation } if action == :deescalate && level >= previous
            return { success: false, reason: :not_reversible } unless Legion::Extensions::Extinction::Helpers::Levels.reversible?(previous)

            required = Legion::Extensions::Extinction::Helpers::Levels.required_authority([previous, level].max)
            return if authority == required

            { success: false, reason: :insufficient_authority, required: required, provided: authority }
          end
        end
      end
    end
  end
end
