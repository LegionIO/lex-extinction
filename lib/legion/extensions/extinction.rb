# frozen_string_literal: true

require 'legion/extensions/extinction/version'
require 'legion/extensions/extinction/containment'
require 'legion/extensions/extinction/settings'
require 'legion/extensions/extinction/helpers/levels'
require 'legion/extensions/extinction/helpers/protocol_state'
require 'legion/extensions/extinction/helpers/archiver'
require 'legion/extensions/extinction/runners/extinction'

module Legion
  module Extensions
    module Extinction
      extend Legion::Extensions::Core if Legion::Extensions.const_defined?(:Core, false)

      def self.transport_required? = false
      def self.skills_required? = false
      def self.remote_invocable? = false
      def self.mcp_tools? = false
      def self.mcp_tools_deferred? = false
      def self.sticky_tools? = false

      def self.data_required? = false
    end
  end
end
