# frozen_string_literal: true

require 'legion/extensions/extinction/runners/extinction'

module Legion
  module Extensions
    module Extinction
      class Client
        include Legion::Extensions::Extinction::Runners::Extinction

        def initialize(**opts)
          opts[:agent_id] = opts[:agent_id].dup.freeze if opts[:agent_id].is_a?(String)
          @opts = opts.freeze
        end

        def segments(**)
          [:extinction]
        end

        def settings(**)
          super().merge(options: @opts)
        end

        # Ordinary options are defaults. A client bound to one agent cannot be
        # retargeted to another agent or to the installation by a later payload.
        def escalate(**kwargs)
          return scope_error if mismatched?(kwargs)

          super(**@opts, **kwargs)
        end

        def deescalate(**kwargs)
          return scope_error if mismatched?(kwargs)

          super(**@opts, **kwargs)
        end

        def extinction_status(**kwargs)
          return scope_error if mismatched?(kwargs)

          super(**@opts, **kwargs)
        end

        def monitor_protocol(**kwargs)
          return scope_error if mismatched?(kwargs)

          super(**@opts, **kwargs)
        end

        def archive_agent(**kwargs)
          return scope_error if mismatched?(kwargs)
          return { success: false, reason: :storage_unavailable } if !@opts[:agent_id].nil? && !local_data_connected?

          super(**@opts, **kwargs)
        end

        def full_termination(**)
          return { success: false, reason: :installation_only } unless @opts[:agent_id].nil?

          super(**@opts, **)
        end

        private

        def mismatched?(kwargs)
          !@opts[:agent_id].nil? && kwargs.key?(:agent_id) && kwargs[:agent_id] != @opts[:agent_id]
        end

        def scope_error
          { success: false, reason: :scope_mismatch }
        end
      end
    end
  end
end
