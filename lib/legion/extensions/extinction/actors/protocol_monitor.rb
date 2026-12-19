# frozen_string_literal: true

module Legion
  module Extensions
    module Extinction
      module Actor
        if defined?(Legion::Extensions::Actors::Every)
          class ProtocolMonitor < Legion::Extensions::Actors::Every
            def runner_class
              Legion::Extensions::Extinction::Runners::Extinction
            end

            def runner_function
              'monitor_protocol'
            end

            def time(**)
              settings[:monitor_interval]
            end

            def run_now?
              false
            end

            def use_runner?
              true
            end

            def check_subtask?
              false
            end

            def generate_task?
              false
            end
          end
        end
      end
    end
  end
end
