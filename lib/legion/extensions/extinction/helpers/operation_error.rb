# frozen_string_literal: true

module Legion
  module Extensions
    module Extinction
      module Helpers
        # Only a fixed operation summary and source locations cross the logging
        # boundary. Drivers can retain query parameters and private payloads.
        class OperationError < IOError
          def initialize(exception:, message:, **)
            super(message)
            set_backtrace(Array(exception.backtrace_locations).map do |frame|
              "#{File.basename(frame.path)}:#{frame.lineno}:in '#{frame.base_label}'"
            end)
          end
        end
      end
    end
  end
end
