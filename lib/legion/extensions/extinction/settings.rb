# frozen_string_literal: true

require 'legion/settings'

module Legion
  module Extensions
    module Extinction
      extend Legion::Settings::Helper

      def self.default_settings(**)
        defaults = Legion::Extensions::Extinction::Settings::DEFAULTS
        defaults.merge(blocked_at: defaults[:blocked_at].dup)
      end

      module Settings
        # These are the latest levels at which protections must take effect.
        # A deployment can withhold a capability earlier, including at level zero.
        LATEST_BLOCK = { mesh: 1, reason: 1, pursue: 1, learn: 2, read: 3 }.freeze
        LATEST_ARCHIVE = 3
        MAX_HISTORY = 500

        DEFAULTS = {
          enabled:               true,
          governance_required:   true,
          stale_threshold_hours: 24,
          monitor_interval:      300,
          archive_on_escalate:   true,
          archive_from_level:    LATEST_ARCHIVE,
          max_history:           MAX_HISTORY,
          blocked_at:            LATEST_BLOCK
        }.freeze

        def self.valid_blocks?(levels:, **)
          levels.is_a?(Hash) && levels.all? do |capability, level|
            maximum = LATEST_BLOCK[capability]
            maximum && level.is_a?(Integer) && level.between?(0, maximum)
          end
        end

        def self.valid_archive?(policy:, **)
          level = policy[:archive_from_level]
          [true, false].include?(policy[:archive_on_escalate]) && level.is_a?(Integer) && level.between?(1, LATEST_ARCHIVE)
        end

        def self.valid_termination?(policy:, **)
          [true, false].include?(policy[:governance_required]) &&
            valid_archive?(policy: policy) && valid_history?(limit: policy[:max_history])
        end

        def self.valid_duration?(value:, **)
          (value.is_a?(Integer) || value.is_a?(Float)) && value.positive? && value.to_f.finite?
        end

        def self.valid_history?(limit:, **)
          limit.is_a?(Integer) && limit.between?(1, MAX_HISTORY)
        end
      end
    end
  end
end
