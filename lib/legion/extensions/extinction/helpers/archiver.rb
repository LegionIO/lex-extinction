# frozen_string_literal: true

require 'time'
require 'legion/extensions/extinction/helpers/protocol_store'

module Legion
  module Extensions
    module Extinction
      module Helpers
        class Archiver
          include Legion::Data::Helper

          def initialize(**)
            @archives = []
          end

          def archive(agent_id:, reason:, metadata: {}, current_level: 0, persist: local_data_connected?, **)
            record = {
              agent_id:       agent_id,
              reason:         reason,
              metadata:       metadata,
              level:          current_level,
              archived_at:    Time.now.utc.iso8601,
              state_snapshot: capture_state_snapshot
            }

            # A durable snapshot must fail if the database disappeared after the policy read.
            Legion::Extensions::Extinction::Helpers::ProtocolStore.new(agent_id: agent_id).archive!(record: record) if persist
            @archives << record
            record
          end

          def all_archives(**)
            @archives.dup
          end

          private

          def capture_state_snapshot
            # Mesh and Privatecore are optional extensions supplied by the host.
            snapshot = {}
            snapshot[:mesh_connected] = true if defined?(Legion::Extensions::Mesh::Runners::Mesh)
            snapshot[:privatecore_active] = true if defined?(Legion::Extensions::Privatecore::Runners::Privatecore)
            snapshot
          end
        end
      end
    end
  end
end
