# frozen_string_literal: true

require 'legion/extensions/extinction/helpers/protocol_store'
require 'legion/extensions/extinction/settings'

module Legion
  module Extensions
    module Extinction
      # Read-only gate for trusted local callers. No runner, worker, event or
      # eraser is loaded or called by a permission check.
      module Containment
        extend Legion::Logging::Helper
        extend Legion::Settings::Helper

        # This entry point can be required before host extension discovery.
        def self.segments(**)
          [:extinction]
        end

        def self.prepare!(**)
          started = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC, :float_millisecond)
          ready = Legion::Extensions::Extinction::Helpers::ProtocolStore.new.prepare!
          elapsed = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC, :float_millisecond) - started
          if ready
            log.info "operation=prepare_extinction_store status=ready duration_ms=#{elapsed.round(2)}"
          else
            log.warn "operation=prepare_extinction_store status=unavailable reason=check_local_database_and_migrations duration_ms=#{elapsed.round(2)}"
          end
          ready
        rescue Sequel::Error, IOError => e
          handle_exception(e, level: :warn, operation: :prepare_extinction_store)
          false
        end

        def self.status(agent_id:, **)
          unless Legion::Extensions::Extinction::Helpers::ProtocolStore.valid_agent?(agent_id: agent_id)
            log.warn 'operation=check_extinction_status status=unavailable reason=invalid_agent'
            return { available: false, level: nil, reason: :invalid_agent }
          end

          started = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC, :float_millisecond)
          policy = Legion::Extensions::Extinction::Helpers::ProtocolStore.new(agent_id: agent_id).effective_policy
          reason = Legion::Extensions::Extinction::Helpers::Levels.level_info(level: policy[:level]).fetch(:name)
          elapsed = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC, :float_millisecond) - started
          log.debug do
            "operation=check_extinction_status agent_id=#{agent_id.inspect} level=#{policy[:level]} reason=#{reason} " \
              "revision=#{policy[:revision]} duration_ms=#{elapsed.round(2)}"
          end
          policy.merge(available: true, reason: reason)
        rescue Sequel::Error, IOError => e
          handle_exception(e, level: :warn, operation: :check_extinction_status, agent_id: agent_id)
          { available: false, level: nil, reason: :unavailable }
        end

        def self.allowed?(agent_id:, capability:, **options)
          allowed_all?(agent_id: agent_id, capabilities: [capability], **options.slice(:revision))
        end

        # One decision reads one policy. No grant or snapshot survives this call.
        def self.allowed_all?(agent_id:, capabilities:, **options)
          known = Legion::Extensions::Extinction::Helpers::Levels::LATEST_BLOCK
          requested = capabilities.dup.freeze if capabilities.is_a?(Array)
          unless requested&.size&.between?(1, known.size)
            log.warn 'operation=allowed_all decision=deny reason=invalid_capabilities'
            return false
          end

          requested.each do |capability|
            next if capability.is_a?(Symbol) && known.key?(capability)

            log.warn "operation=allowed capability=#{capability.inspect} decision=deny reason=unknown_capability"
            return false
          end
          unless requested.uniq.size == requested.size
            log.warn "operation=allowed_all capabilities=#{requested.join(',')} decision=deny reason=duplicate_capability"
            return false
          end

          config = settings
          levels = config[:blocked_at] if config.is_a?(Hash)
          levels = levels.dup.freeze if levels.is_a?(Hash)
          unless Legion::Extensions::Extinction::Helpers::Levels.valid_blocks?(levels: levels)
            requested.each { |name| log.warn "operation=allowed capability=#{name} decision=deny reason=invalid_blocked_at" }
            return false
          end

          result = status(agent_id: agent_id)
          revision = options.slice(:revision)
          decisions = requested.map do |capability|
            permitted?(agent_id: agent_id, capability: capability, threshold: levels.fetch(capability), result: result, **revision)
          end
          decisions.all?
        end

        def self.permitted?(agent_id:, capability:, threshold:, result:, **options)
          denial = if !result[:available]
                     result[:reason] || :unavailable
                   elsif result[:level] >= threshold
                     :blocked_at_level
                   elsif options.key?(:revision) && !result[:revision].eql?(options[:revision])
                     :stale_revision
                   end
          log.debug do
            "operation=allowed agent_id=#{agent_id.inspect} capability=#{capability} decision=#{denial ? :deny : :allow} " \
              "reason=#{denial || :permitted} level=#{result[:level]} threshold=#{threshold} revision=#{result[:revision]}"
          end
          denial.nil?
        end
        private_class_method :permitted?
      end
    end
  end
end
