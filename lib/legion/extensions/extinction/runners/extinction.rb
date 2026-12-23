# frozen_string_literal: true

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

          # This is the complete acknowledgement for the existing installation
          # request. A trace count or a generic success cannot attest to storage.
          ERASURE_EVIDENCE = {
            success: true, status: :completed, durable: true, erased: true,
            scope: :installation, agent_id: 'self'
          }.freeze
          private_constant :ERASURE_EVIDENCE

          def escalate(level:, authority:, reason:, agent_id: nil, expected_simulation: nil, **)
            started = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC, :float_millisecond)
            if invalid_agent?(agent_id)
              log.warn 'operation=escalate decision=deny reason=invalid_agent'
              return { success: false, reason: :invalid_agent }
            end

            # The existing erasure effects are installation-wide. Never invoke
            # them in response to a transition addressed to just one agent.
            if !agent_id.nil? && level == 4
              log.warn "operation=escalate agent_id=#{agent_id.inspect} level=4 decision=deny reason=installation_only"
              return { success: false, reason: :installation_only }
            end

            archive = settings[:archive_on_escalate]
            from_level = settings[:archive_from_level]
            unless Legion::Extensions::Extinction::Helpers::Levels.valid_archive?(enabled: archive, from_level: from_level)
              log.warn 'operation=escalate decision=deny reason=invalid_archive_settings'
              return { success: false, reason: :invalid_settings }
            end

            result = protocol_state(agent_id: agent_id).escalate(level: level, authority: authority, reason: reason,
                                                                 expected_simulation: expected_simulation)
            unless result[:success]
              log.warn "operation=escalate agent_id=#{agent_id.inspect} level=#{level.inspect} decision=deny reason=#{result[:reason]}"
              return result
            end
            elapsed = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC, :float_millisecond) - started
            log.info "operation=escalate agent_id=#{agent_id.inspect} from=#{result[:previous_level]} to=#{result[:current_level]} " \
                     "authority=#{authority} simulated=#{result[:simulated] == true} duration_ms=#{elapsed.round(2)}"
            return result if result[:simulated]

            if agent_id.nil?
              effect = enforce_escalation_effects(level)
              result = result.merge(erasure: effect) if level == 4
            end
            emit_escalation_event(level: level, authority: authority, reason: reason, agent_id: agent_id)
            record_audit(action: :escalate, details: { level: level, authority: authority, reason: reason, agent_id: agent_id }.compact)

            archive_agent(agent_id: agent_id, reason: "auto-archive at level #{level}", metadata: { triggered_by: :escalate }) if archive && level >= from_level

            result
          rescue Sequel::Error, IOError => e
            raise if result&.dig(:success)

            handle_exception(e, level: :warn, operation: :escalate, agent_id: agent_id, level_requested: level)
            { success: false, reason: :storage_unavailable }
          end

          def deescalate(target_level:, authority:, reason:, agent_id: nil, **)
            started = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC, :float_millisecond)
            if invalid_agent?(agent_id)
              log.warn 'operation=deescalate decision=deny reason=invalid_agent'
              return { success: false, reason: :invalid_agent }
            end

            result = protocol_state(agent_id: agent_id).deescalate(target_level: target_level, authority: authority, reason: reason)
            unless result[:success]
              log.warn "operation=deescalate agent_id=#{agent_id.inspect} level=#{target_level.inspect} decision=deny reason=#{result[:reason]}"
              return result
            end
            elapsed = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC, :float_millisecond) - started
            log.info "operation=deescalate agent_id=#{agent_id.inspect} from=#{result[:previous_level]} to=#{target_level} " \
                     "authority=#{authority} simulated=#{result[:simulated] == true} duration_ms=#{elapsed.round(2)}"
            return result if result[:simulated]

            emit_deescalation_event(target_level: target_level, authority: authority, reason: reason, agent_id: agent_id)
            record_audit(action:  :deescalate,
                         details: { target_level: target_level, authority: authority, reason: reason, agent_id: agent_id }.compact)

            result
          rescue Sequel::Error, IOError => e
            handle_exception(e, level: :warn, operation: :deescalate, agent_id: agent_id, target_level: target_level)
            { success: false, reason: :storage_unavailable }
          end

          def extinction_status(agent_id: nil, **)
            if invalid_agent?(agent_id)
              log.warn 'operation=extinction_status status=unavailable reason=invalid_agent'
              return { success: false, reason: :invalid_agent }
            end

            state = protocol_state(agent_id: agent_id).to_h
            level_info = Legion::Extensions::Extinction::Helpers::Levels.level_info(level: state[:current_level])
            log.debug do
              "operation=extinction_status agent_id=#{agent_id.inspect} level=#{state[:current_level]} " \
                "simulated=#{state[:simulated]} history_count=#{state[:history_count]}"
            end
            { success: true, state: state, level_info: level_info }
          rescue Sequel::Error, IOError => e
            handle_exception(e, level: :warn, operation: :extinction_status, agent_id: agent_id)
            { success: false, reason: :storage_unavailable }
          end

          def monitor_protocol(agent_id: nil, **)
            started = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC, :float_millisecond)
            if invalid_agent?(agent_id)
              log.warn 'operation=monitor_protocol status=unavailable reason=invalid_agent'
              return { success: false, reason: :invalid_agent }
            end

            threshold_hours = settings[:stale_threshold_hours]
            unless Legion::Extensions::Extinction::Helpers::Levels.valid_duration?(value: threshold_hours)
              log.warn 'operation=monitor_protocol status=unavailable reason=invalid_stale_threshold_hours'
              return { success: false, reason: :invalid_settings }
            end

            state = protocol_state(agent_id: agent_id).to_h
            last_change = state[:last_change]
            stale       = false

            if last_change
              changed_at = transition_time(last_change[:at])
              return { success: false, reason: :invalid_timestamp } unless changed_at

              stale = (Time.now.utc - changed_at) > (threshold_hours * 3600)
            end

            elapsed = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC, :float_millisecond) - started
            if stale
              log.warn "operation=monitor_protocol agent_id=#{agent_id.inspect} level=#{state[:current_level]} status=stale " \
                       "last_change=#{last_change[:at]} threshold_hours=#{threshold_hours} duration_ms=#{elapsed.round(2)}"
            else
              log.debug do
                "operation=monitor_protocol agent_id=#{agent_id.inspect} level=#{state[:current_level]} status=current " \
                  "history_count=#{state[:history_count]} threshold_hours=#{threshold_hours} duration_ms=#{elapsed.round(2)}"
              end
            end
            {
              success:    true,
              state:      state,
              stale:      stale,
              checked_at: Time.now.utc.iso8601
            }
          rescue Sequel::Error, IOError => e
            handle_exception(e, level: :warn, operation: :monitor_protocol, agent_id: agent_id)
            { success: false, reason: :storage_unavailable }
          end

          def archive_agent(agent_id:, reason:, metadata: {}, **)
            if invalid_agent?(agent_id)
              log.warn 'operation=archive_agent decision=deny reason=invalid_agent'
              return { success: false, reason: :invalid_agent }
            end

            simulated = agent_id.nil? && !local_data_connected?
            level = if simulated
                      protocol_state.current_level
                    else
                      Legion::Extensions::Extinction::Helpers::ProtocolStore.new(agent_id: agent_id).effective_policy.fetch(:level)
                    end
            record = Legion::Extensions::Extinction::Helpers::Archiver.new.archive(
              agent_id: agent_id, reason: reason, metadata: metadata, current_level: level, persist: !simulated
            )
            log.info "operation=archive_agent agent_id=#{agent_id.inspect} level=#{level} simulated=#{simulated} archived_at=#{record[:archived_at]}"
            return { success: true, simulated: true, archive: record } if simulated

            record_audit(action: :archive, details: { agent_id: agent_id, reason: reason })
            { success: true, archive: record }
          rescue Sequel::Error, IOError => e
            handle_exception(e, level: :warn, operation: :archive_agent, agent_id: agent_id)
            { success: false, reason: :storage_unavailable }
          end

          def full_termination(agent_id:, authority:, reason:, **)
            if invalid_agent?(agent_id)
              log.warn 'operation=full_termination decision=deny reason=invalid_agent'
              return { success: false, reason: :invalid_agent }
            end

            required = Legion::Extensions::Extinction::Helpers::Levels.required_authority(level: 4)
            unless authority == required
              log.warn "operation=full_termination decision=deny reason=insufficient_authority required=#{required}"
              return { success: false, reason: :insufficient_authority, required: required, provided: authority }
            end

            gate = governance_check(authority: authority)
            unless gate[:success]
              log.warn "operation=full_termination decision=deny reason=#{gate[:reason]}"
              return gate
            end

            connection = local_data_connection if local_data_connected?
            archive_result = archive_agent(agent_id: agent_id, reason: reason,
                                           metadata: { termination: true, authority: authority })
            return archive_result unless archive_result[:success]

            if connection && !connection.equal?(local_data_connection)
              log.warn 'operation=full_termination decision=deny reason=storage_changed_after_archive'
              return { success: false, reason: :storage_unavailable }
            end

            escalate_result = escalate(level: 4, authority: authority, reason: reason, expected_simulation: archive_result[:simulated] == true)
            return escalate_result unless escalate_result[:success]
            unless escalate_result[:simulated] || escalate_result[:erasure] == :confirmed
              return escalate_result.merge(success: false, reason: :erasure_unconfirmed)
            end

            result = { success: true, agent_id: agent_id, archive: archive_result[:archive], terminated_at: Time.now.utc.iso8601 }
            return result.merge(simulated: true) if escalate_result[:simulated]

            record_audit(action: :full_termination, details: { agent_id: agent_id, authority: authority, reason: reason })
            log.info "operation=full_termination scope=installation agent_id=#{agent_id.inspect} erasure=confirmed terminated_at=#{result[:terminated_at]}"
            result.merge(erasure: :confirmed)
          end

          private

          def invalid_agent?(agent_id)
            !agent_id.nil? && !Legion::Extensions::Extinction::Helpers::ProtocolStore.valid_agent?(agent_id: agent_id)
          end

          def transition_time(value)
            raise ArgumentError, 'invalid transition timestamp' unless value.is_a?(String) && value.ascii_only?

            parsed = Time.iso8601(value)
            # Time.iso8601 can normalize invalid calendar dates into the next month.
            raise ArgumentError, 'invalid transition timestamp' unless value.start_with?(parsed.strftime('%FT%T'))

            parsed
          rescue ArgumentError, RangeError => e
            handle_exception(e, level: :warn, operation: :monitor_protocol)
            nil
          end

          def protocol_state(agent_id: nil)
            return Legion::Extensions::Extinction::Helpers::ProtocolState.new(agent_id: agent_id) unless agent_id.nil?

            @protocol_state ||= Legion::Extensions::Extinction::Helpers::ProtocolState.new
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
              log.warn '[extinction] notifying privatecore of memory lockdown' if defined?(Legion::Extensions::Privatecore::Runners::Privatecore)
              emit_level_event(level, reason)
            when 4
              log.warn '[extinction] irreversible level 4 containment recorded'
              emit_level_event(level, reason)
              trigger_cryptographic_erasure
            end
          end

          # Privatecore is an optional extension. Only the host can load it.
          def trigger_cryptographic_erasure
            if defined?(Legion::Extensions::Privatecore::Runners::Privatecore) && defined?(Legion::Extensions::Privatecore::Client)
              client = Legion::Extensions::Privatecore::Client.new
            end
            unless client.respond_to?(:full_erasure)
              log.warn '[extinction] privatecore erasure unavailable'
              return :unavailable
            end

            response = client.full_erasure(traces: [], agent_id: 'self')
            unless erasure_confirmed?(response)
              log.error '[extinction] privatecore did not confirm erasure'
              return :unconfirmed
            end

            log.warn '[extinction] privatecore confirmed erasure'
            :confirmed
          rescue StandardError => e
            handle_exception(e, level: :error, handled: false, operation: :trigger_cryptographic_erasure)
            raise
          end

          def erasure_confirmed?(response)
            return false unless response.instance_of?(Hash) && ERASURE_EVIDENCE.eql?(response.except(:receipt_id))

            receipt = response.fetch(:receipt_id, nil)
            receipt.instance_of?(String) && receipt.ascii_only? && receipt.match?(/\A[A-Za-z0-9][A-Za-z0-9_-]{15,127}\z/)
          end

          # The optional LegionIO host supplies the event bus. Standalone
          # clients keep their local records without emitting host notifications.
          def emit_escalation_event(level:, authority:, reason:, agent_id:)
            payload = { level: level, authority: authority, reason: reason, agent_id: agent_id, at: Time.now.utc.iso8601 }.compact
            name = agent_id.nil? ? 'extinction.escalated' : 'extinction.agent.escalated'
            Legion::Events.emit(name, **payload) if defined?(Legion::Events)
          rescue IOError, SystemCallError, Sequel::Error => e
            handle_exception(e, level: :warn, operation: :emit_escalation_event, agent_id: agent_id, event: name)
          end

          def emit_deescalation_event(target_level:, authority:, reason:, agent_id:)
            payload = { target_level: target_level, authority: authority, reason: reason, agent_id: agent_id, at: Time.now.utc.iso8601 }.compact
            name = agent_id.nil? ? 'extinction.deescalated' : 'extinction.agent.deescalated'
            Legion::Events.emit(name, **payload) if defined?(Legion::Events)
          rescue IOError, SystemCallError, Sequel::Error => e
            handle_exception(e, level: :warn, operation: :emit_deescalation_event, agent_id: agent_id, event: name)
          end

          def emit_level_event(level, reason)
            return unless defined?(Legion::Events)

            log.info "[extinction] emitting extinction.level_#{level} event"
            Legion::Events.emit("extinction.level_#{level}", level: level, reason: reason, at: Time.now.utc.iso8601)
          rescue IOError, SystemCallError, Sequel::Error => e
            handle_exception(e, level: :error, operation: :emit_level_event, containment_level: level)
          end

          # Governance and Audit are optional extensions installed by the host.
          def governance_check(authority:, level: 4)
            required = settings[:governance_required]
            archive_valid = Legion::Extensions::Extinction::Helpers::Levels.valid_archive?(
              enabled: settings[:archive_on_escalate], from_level: settings[:archive_from_level]
            )
            history_valid = Legion::Extensions::Extinction::Helpers::Levels.valid_history?(limit: settings[:max_history])
            return { success: false, reason: :invalid_settings } unless [true, false].include?(required) && archive_valid && history_valid

            return { success: true } unless required
            return { success: true } unless defined?(Legion::Extensions::Agentic::Social::Governance)
            return { success: false, reason: :governance_unavailable } unless defined?(Legion::Extensions::Agentic::Social::Governance::Client)

            log.info "[extinction] governance check: authority=#{authority} level=#{level}"
            review = Legion::Extensions::Agentic::Social::Governance::Client.new.validate_action(
              layer: :human_deliberation, action: "extinction_escalate_#{level}"
            )

            if review[:allowed] == true
              { success: true }
            else
              { success: false, reason: :governance_blocked, details: review[:reason] }
            end
          rescue IOError, SystemCallError, Sequel::Error => e
            handle_exception(e, level: :error, operation: :governance_check, containment_level: level)
            { success: false, reason: 'governance unavailable' }
          end

          def record_audit(action:, details: {})
            return unless defined?(Legion::Audit)

            Legion::Audit.record(
              event_type:   'lifecycle_transition',
              principal_id: 'extinction',
              action:       action.to_s,
              resource:     'extinction/protocol',
              source:       'system',
              detail:       details
            )
          rescue IOError, SystemCallError, Sequel::Error => e
            handle_exception(e, level: :warn, operation: :record_audit, action: action)
          end
        end
      end
    end
  end
end
