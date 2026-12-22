# frozen_string_literal: true

require 'legion/settings'
require 'legion/extensions/extinction/helpers/levels'

module Legion
  module Extensions
    module Extinction
      def self.default_settings(**)
        {
          enabled:               true,
          governance_required:   true,
          stale_threshold_hours: 24,
          monitor_interval:      300,
          archive_on_escalate:   true,
          archive_from_level:    Legion::Extensions::Extinction::Helpers::Levels::LATEST_ARCHIVE,
          max_history:           Legion::Extensions::Extinction::Helpers::Levels::MAX_HISTORY,
          blocked_at:            Legion::Extensions::Extinction::Helpers::Levels::LATEST_BLOCK.dup
        }
      end
    end
  end
end

# GAIA and standalone clients can load the gate before extension discovery.
Legion::Settings.get.load_module_settings(extensions: { extinction: Legion::Extensions::Extinction.default_settings })
