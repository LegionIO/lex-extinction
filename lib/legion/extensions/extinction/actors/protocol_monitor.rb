# frozen_string_literal: true

require 'legion/extensions/extinction/settings'

module Legion
  module Extensions
    module Extinction
      module Actor
        class ProtocolMonitor < Legion::Extensions::Actors::Every
          check_subtask false

          def runner_class
            Legion::Extensions::Extinction::Runners::Extinction
          end

          def function
            :monitor_protocol
          end

          def time(**)
            interval = settings[:monitor_interval]
            unless Legion::Extensions::Extinction::Helpers::Levels.valid_duration?(value: interval)
              raise ArgumentError, 'extensions.extinction.monitor_interval must be a finite positive number of seconds'
            end

            log.debug { "operation=schedule_protocol_monitor interval_seconds=#{interval} function=#{function}" }
            interval
          end
        end
      end
    end
  end
end
