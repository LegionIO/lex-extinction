# frozen_string_literal: true

module Legion
  module Extensions
    module Extinction
      module Helpers
        module Levels
          # These are the fixed upper bounds, even for caller-supplied overrides.
          LATEST_BLOCK = { mesh: 1, reason: 1, pursue: 1, learn: 2, read: 3 }.freeze
          LATEST_ARCHIVE = 3
          MAX_HISTORY = 500

          LEVELS = {
            0 => {
              name:               :normal,
              authority_required: nil,
              reversible:         true,
              description:        'No extinction active'
            }.freeze,
            1 => {
              name:               :mesh_isolation,
              authority_required: :governance_council,
              reversible:         true,
              description:        'Disconnect from mesh network'
            }.freeze,
            2 => {
              name:               :capability_suspension,
              authority_required: :governance_council,
              reversible:         true,
              description:        'Suspend all non-essential capabilities'
            }.freeze,
            3 => {
              name:               :memory_lockdown,
              authority_required: :council_plus_executive,
              reversible:         true,
              description:        'Lock all memory writes, read-only mode'
            }.freeze,
            4 => {
              name:               :cryptographic_erasure,
              authority_required: :physical_keyholders,
              reversible:         false,
              description:        'Erase all memory, terminate all workers'
            }.freeze
          }.freeze

          def self.valid_level?(level:, **)
            LEVELS.key?(level)
          end

          def self.required_authority(level:, **)
            info = LEVELS[level]
            info ? info[:authority_required] : nil
          end

          def self.reversible?(level:, **)
            info = LEVELS[level]
            return false unless info

            info[:reversible]
          end

          def self.level_info(level:, **)
            LEVELS[level]
          end

          def self.valid_blocks?(levels:, **)
            return false unless levels.is_a?(Hash) && levels.size == LATEST_BLOCK.size

            LATEST_BLOCK.all? do |capability, maximum|
              level = levels.fetch(capability, nil)
              level.is_a?(Integer) && level.between?(0, maximum)
            end
          end

          def self.valid_archive?(enabled:, from_level:, **)
            [true, false].include?(enabled) && from_level.is_a?(Integer) && from_level.between?(1, LATEST_ARCHIVE)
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
end
