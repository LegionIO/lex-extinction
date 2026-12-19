# frozen_string_literal: true

require 'legion/extensions/extinction/helpers/operation_error'
require 'legion/extensions/extinction/helpers/protocol_store'
require 'legion/extensions/extinction/settings'

module Legion
  module Extensions
    module Extinction
      # Read-only gate for trusted local callers. No runner, worker, event or
      # eraser is loaded or called by a permission check.
      module Containment
        extend Legion::Logging::Helper

        def self.prepare!(**)
          Legion::Extensions::Extinction::Helpers::ProtocolStore.new.prepare!
        rescue Sequel::Error, IOError => e
          error = Legion::Extensions::Extinction::Helpers::OperationError.new(exception: e, message: 'Containment storage preparation failed')
          handle_exception(error, level: :warn, operation: :prepare_extinction_store, error_type: e.class.name)
          false
        end

        def self.status(agent_id:, **)
          unless Legion::Extensions::Extinction::Helpers::ProtocolStore.valid_agent?(agent_id: agent_id)
            return { available: false, level: nil, reason: :invalid_agent }
          end

          policy = Legion::Extensions::Extinction::Helpers::ProtocolStore.new(agent_id: agent_id).effective_policy
          policy.merge(available: true, reason: Legion::Extensions::Extinction::Helpers::Levels.level_info(policy[:level]).fetch(:name))
        rescue Sequel::Error, IOError => e
          error = Legion::Extensions::Extinction::Helpers::OperationError.new(exception: e, message: 'Containment status unavailable')
          handle_exception(error, level: :warn, operation: :check_extinction_status, error_type: e.class.name)
          { available: false, level: nil, reason: :unavailable }
        end

        def self.allowed?(agent_id:, capability:, **options)
          # This read-only entry point also works before host registration.
          configured = Legion::Extensions::Extinction.settings
          return false unless configured.is_a?(Hash)

          defaults = Legion::Extensions::Extinction.default_settings[:blocked_at]
          overrides = configured.fetch(:blocked_at, defaults)
          return false unless overrides.is_a?(Hash)

          levels = defaults.merge(overrides)
          return false unless Legion::Extensions::Extinction::Settings.valid_blocks?(levels: levels)

          threshold = levels[capability]
          return false unless threshold

          result = status(agent_id: agent_id)
          result[:available] && result[:level] < threshold &&
            (!options.key?(:revision) || result[:revision].eql?(options[:revision]))
        end
      end
    end
  end
end
