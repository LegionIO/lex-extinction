# frozen_string_literal: true

require 'legion/extensions/extinction/helpers/operation_error'
require 'legion/extensions/extinction/helpers/levels'
require 'legion/extensions/extinction/helpers/protocol_state'
require 'legion/extensions/extinction/helpers/archiver'
require 'legion/extensions/extinction/settings'
require 'legion/logging'

module Legion
  module Extensions
    module Extinction
      module Runners
        module Extinction
          include Legion::Data::Helper
          include Legion::Settings::Helper
          extend self

          def escalate(level:, authority:, reason:, agent_id: nil, **)
            # The existing erasure effects are installation-wide. Never invoke
            # them in response to a transition addressed to just one agent.
            return { success: false, reason: :installation_only } if !agent_id.nil? && level == 4

            configuration = Legion::Extensions::Extinction.default_settings.merge(settings)
            return { success: false, reason: :invalid_settings } unless Legion::Extensions::Extinction::Settings.valid_archive?(policy: configuration)

            result = protocol_state(agent_id: agent_id).escalate(level: level, authority: authority, reason: reason)
            return result if !result[:success] || result[:simulated]

            enforce_escalation_effects(level) if agent_id.nil?
            emit_escalation_event(level: level, authority: authority, reason: reason, agent_id: agent_id)
            record_audit(action: :escalate, details: { level: level, authority: authority, reason: reason, agent_id: agent_id }.compact)

            if configuration[:archive_on_escalate] && level >= configuration[:archive_from_level]
              archive_agent(agent_id: agent_id || 'self', reason: "auto-archive at level #{level}", metadata: { triggered_by: :escalate })
            end

            result
          rescue Sequel::Error, IOError => e
            raise if result&.dig(:success)

            error = Legion::Extensions::Extinction::Helpers::OperationError.new(exception: e, message: 'Containment store unavailable')
            handle_exception(error, level: :warn, operation: :escalate, error_type: e.class.name)
            { success: false, reason: :storage_unavailable }
          end

          def deescalate(target_level:, authority:, reason:, agent_id: nil, **)
            result = protocol_state(agent_id: agent_id).deescalate(target_level: target_level, authority: authority, reason: reason)
            return result if !result[:success] || result[:simulated]

            emit_deescalation_event(target_level: target_level, authority: authority, reason: reason, agent_id: agent_id)
            record_audit(action:  :deescalate,
                         details: { target_level: target_level, authority: authority, reason: reason, agent_id: agent_id }.compact)

            result
          rescue Sequel::Error, IOError => e
            error = Legion::Extensions::Extinction::Helpers::OperationError.new(exception: e, message: 'Containment store unavailable')
            handle_exception(error, level: :warn, operation: :deescalate, error_type: e.class.name)
            { success: false, reason: :storage_unavailable }
          end

          def extinction_status(agent_id: nil, **)
            state = protocol_state(agent_id: agent_id).to_h
            level_info = Legion::Extensions::Extinction::Helpers::Levels.level_info(state[:current_level])
            { success: true, state: state, level_info: level_info }
          rescue Sequel::Error, IOError => e
            error = Legion::Extensions::Extinction::Helpers::OperationError.new(exception: e, message: 'Containment store unavailable')
            handle_exception(error, level: :warn, operation: :extinction_status, error_type: e.class.name)
            { success: false, reason: :storage_unavailable }
          end

          def monitor_protocol(agent_id: nil, **)
            threshold_hours = Legion::Extensions::Extinction.default_settings.merge(settings)[:stale_threshold_hours]
            return { success: false, reason: :invalid_settings } unless Legion::Extensions::Extinction::Settings.valid_duration?(value: threshold_hours)

            state = protocol_state(agent_id: agent_id).to_h
            last_change = state[:last_change]
            stale       = false

            if last_change
              changed_at = Time.iso8601(last_change[:at])
              stale = (Time.now.utc - changed_at) > (threshold_hours * 3600)
            end

            {
              success:    true,
              state:      state,
              stale:      stale,
              checked_at: Time.now.utc.iso8601
            }
          rescue Sequel::Error, IOError => e
            error = Legion::Extensions::Extinction::Helpers::OperationError.new(exception: e, message: 'Containment store unavailable')
            handle_exception(error, level: :warn, operation: :monitor_protocol, error_type: e.class.name)
            { success: false, reason: :storage_unavailable }
          end

          def archive_agent(agent_id:, reason:, metadata: {}, **)
            simulated = !local_data_connected?
            level = if simulated
                      protocol_state.current_level
                    else
                      Legion::Extensions::Extinction::Helpers::ProtocolStore.new(agent_id: agent_id).effective_policy.fetch(:level)
                    end
            record = archiver.archive(agent_id: agent_id, reason: reason, metadata: metadata,
                                      current_level: level)
            return { success: true, simulated: true, archive: record } if simulated

            record_audit(action: :archive, details: { agent_id: agent_id, reason: reason })
            { success: true, archive: record }
          rescue Sequel::Error, IOError => e
            error = Legion::Extensions::Extinction::Helpers::OperationError.new(exception: e, message: 'Containment store unavailable')
            handle_exception(error, level: :warn, operation: :archive_agent, error_type: e.class.name)
            { success: false, reason: :storage_unavailable }
          end

          def full_termination(agent_id:, authority:, reason:, **)
            gate = governance_check(authority: authority)
            return gate unless gate[:success]

            archive_result = archive_agent(agent_id: agent_id, reason: reason,
                                           metadata: { termination: true, authority: authority })
            return archive_result unless archive_result[:success]

            escalate_result = escalate(level: 4, authority: authority, reason: reason)
            return escalate_result unless escalate_result[:success]

            result = { success: true, agent_id: agent_id, archive: archive_result[:archive], terminated_at: Time.now.utc.iso8601 }
            return result.merge(simulated: true) if escalate_result[:simulated]

            record_audit(action: :full_termination, details: { agent_id: agent_id, authority: authority, reason: reason })
            result
          end

          # Reset internal state for test isolation
          def reset!(**)
            @protocol_state = nil
            @archiver = nil
          end

          private

          def protocol_state(agent_id: nil)
            return Legion::Extensions::Extinction::Helpers::ProtocolState.new(agent_id: agent_id) unless agent_id.nil?

            @protocol_state ||= Legion::Extensions::Extinction::Helpers::ProtocolState.new
          end

          def archiver
            @archiver ||= Legion::Extensions::Extinction::Helpers::Archiver.new
          end

          def enforce_escalation_effects(level)
            reason = "escalation to level #{level}"
            case level
            when 1
              # Mesh disconnect depends on lex-mesh responding to the extinction.level_1 event
              log.info '[extinction] mesh isolation: disconnecting from mesh'
              emit_level_event(level, reason)
            when 2
              # Capability suspension depends on extensions responding to the extinction.level_2 event
              log.warn '[extinction] capability suspension: suspending non-essential capabilities'
              emit_level_event(level, reason)
            when 3
              # Memory write lock depends on lex-privatecore responding to the extinction.level_3 event
              log.warn '[extinction] memory lockdown: locking all memory writes'
              log.warn '[extinction] notifying privatecore of memory lockdown' if defined?(Legion::Extensions::Privatecore)
              emit_level_event(level, reason)
            when 4
              log.warn '[extinction] cryptographic erasure: beginning irreversible termination'
              emit_level_event(level, reason)
              trigger_cryptographic_erasure
            end
          end

          # Privatecore is an optional extension. Only the host can load it.
          def trigger_cryptographic_erasure
            if defined?(Legion::Extensions::Privatecore::Runners::Privatecore)
              log.info '[extinction] invoking privatecore cryptographic erasure'
              client = Legion::Extensions::Privatecore::Client.new if defined?(Legion::Extensions::Privatecore::Client)
              client&.full_erasure(traces: [], agent_id: 'self')
            end
            log.warn '[extinction] cryptographic erasure complete'
          end

          # The optional LegionIO host supplies the event bus. Standalone
          # clients keep their local records without emitting host notifications.
          def emit_escalation_event(level:, authority:, reason:, agent_id:)
            payload = { level: level, authority: authority, reason: reason, agent_id: agent_id, at: Time.now.utc.iso8601 }.compact
            name = agent_id.nil? ? 'extinction.escalated' : 'extinction.agent.escalated'
            Legion::Events.emit(name, payload) if defined?(Legion::Events)
          rescue IOError, SystemCallError, Sequel::Error => e
            error = Legion::Extensions::Extinction::Helpers::OperationError.new(exception: e, message: 'Containment escalation notification failed')
            handle_exception(error, level: :warn, operation: :emit_escalation_event, error_type: e.class.name)
          end

          def emit_deescalation_event(target_level:, authority:, reason:, agent_id:)
            payload = { target_level: target_level, authority: authority, reason: reason, agent_id: agent_id, at: Time.now.utc.iso8601 }.compact
            name = agent_id.nil? ? 'extinction.deescalated' : 'extinction.agent.deescalated'
            Legion::Events.emit(name, payload) if defined?(Legion::Events)
          rescue IOError, SystemCallError, Sequel::Error => e
            error = Legion::Extensions::Extinction::Helpers::OperationError.new(exception: e, message: 'Containment de-escalation notification failed')
            handle_exception(error, level: :warn, operation: :emit_deescalation_event, error_type: e.class.name)
          end

          def emit_level_event(level, reason)
            return unless defined?(Legion::Events)

            log.info "[extinction] emitting extinction.level_#{level} event"
            Legion::Events.emit("extinction.level_#{level}", { level: level, reason: reason, at: Time.now.utc.iso8601 })
          rescue IOError, SystemCallError, Sequel::Error => e
            error = Legion::Extensions::Extinction::Helpers::OperationError.new(exception: e, message: 'Containment level notification failed')
            handle_exception(error, level: :error, operation: :emit_level_event, error_type: e.class.name)
          end

          # Governance and Audit are optional extensions installed by the host.
          def governance_check(authority:, level: 4)
            configuration = Legion::Extensions::Extinction.default_settings.merge(settings)
            return { success: false, reason: :invalid_settings } unless Legion::Extensions::Extinction::Settings.valid_termination?(policy: configuration)

            return { success: true } unless configuration[:governance_required]
            return { success: true } unless defined?(Legion::Extensions::Agentic::Social::Governance)

            log.info "[extinction] governance check: authority=#{authority} level=#{level}"
            review = Legion::Extensions::Agentic::Social::Governance::Runners::Governance.validate_action(
              action: "extinction_escalate_#{level}"
            )

            if review[:allowed]
              { success: true }
            else
              { success: false, reason: :governance_blocked, details: review[:reasons] }
            end
          rescue IOError, SystemCallError, Sequel::Error => e
            error = Legion::Extensions::Extinction::Helpers::OperationError.new(exception: e, message: 'Containment governance check failed')
            handle_exception(error, level: :error, operation: :governance_check, error_type: e.class.name)
            { success: false, reason: 'governance unavailable' }
          end

          def record_audit(action:, details: {})
            return unless defined?(Legion::Extensions::Audit::Runners::Audit)

            Legion::Extensions::Audit::Runners::Audit.record(
              entity_type: 'extinction',
              entity_id:   'protocol',
              action:      action,
              details:     details
            )
          rescue IOError, SystemCallError, Sequel::Error => e
            error = Legion::Extensions::Extinction::Helpers::OperationError.new(exception: e, message: 'Containment audit failed')
            handle_exception(error, level: :warn, operation: :record_audit, error_type: e.class.name)
          end
        end
      end
    end
  end
end
