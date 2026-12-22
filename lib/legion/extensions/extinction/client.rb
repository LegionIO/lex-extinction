# frozen_string_literal: true

require 'legion/extensions/extinction/runners/extinction'

module Legion
  module Extensions
    module Extinction
      class Client
        include Legion::Extensions::Extinction::Runners::Extinction

        attr_reader :options

        def initialize(**opts)
          opts[:agent_id] = opts[:agent_id].dup.freeze if opts[:agent_id].is_a?(String)
          @options = opts.freeze
        end

        def segments(**)
          [:extinction]
        end

        # Only a client can discard its own in-memory simulation.
        def reset!(**)
          @protocol_state = nil
        end

        # Ordinary options are defaults. A client bound to one agent cannot be
        # retargeted to another agent or to the installation by a later payload.
        def escalate(**kwargs)
          return scope_error if mismatched?(kwargs)

          super(**options, **kwargs)
        end

        def deescalate(**kwargs)
          return scope_error if mismatched?(kwargs)

          super(**options, **kwargs)
        end

        def extinction_status(**kwargs)
          return scope_error if mismatched?(kwargs)

          super(**options, **kwargs)
        end

        def monitor_protocol(**kwargs)
          return scope_error if mismatched?(kwargs)

          super(**options, **kwargs)
        end

        def archive_agent(**kwargs)
          return scope_error if mismatched?(kwargs)

          super(**options, **kwargs)
        end

        def full_termination(**)
          unless options[:agent_id].nil?
            reason = invalid_agent?(options[:agent_id]) ? :invalid_agent : :installation_only
            log.warn "operation=full_termination decision=deny reason=#{reason}"
            return { success: false, reason: reason }
          end

          super(**options, **)
        end

        private

        def mismatched?(kwargs)
          !options[:agent_id].nil? && kwargs.key?(:agent_id) && kwargs[:agent_id] != options[:agent_id]
        end

        def scope_error
          log.warn "operation=check_scope agent_id=#{options[:agent_id].inspect} decision=deny reason=scope_mismatch"
          { success: false, reason: :scope_mismatch }
        end
      end
    end
  end
end
