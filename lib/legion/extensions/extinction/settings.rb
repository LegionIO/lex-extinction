# frozen_string_literal: true

require 'legion/settings'

module Legion
  module Extensions
    module Extinction
      def self.default_settings(**)
        Legion::Extensions::Extinction::Settings::DEFAULTS.dup
      end

      module Settings
        DEFAULTS = {
          enabled:               true,
          governance_required:   true,
          stale_threshold_hours: 24,
          monitor_interval:      300,
          archive_on_escalate:   true,
          max_history:           500
        }.freeze
      end
    end
  end
end
