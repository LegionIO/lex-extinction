# frozen_string_literal: true

require 'bundler/setup'
require 'legion/logging'
require 'legion/settings'
require 'legion/cache/helper'
require 'legion/crypt/helper'
require 'legion/data/helper'
require 'legion/json/helper'
require 'legion/transport/helper'

module Legion
  module Extensions
    module Helpers
      module Lex
        include Legion::Logging::Helper
        include Legion::Settings::Helper
        include Legion::Cache::Helper
        include Legion::Crypt::Helper
        include Legion::Data::Helper
        include Legion::JSON::Helper
        include Legion::Transport::Helper
      end
    end

    module Actors
      class Every
        include Legion::Extensions::Helpers::Lex

        def self.check_subtask(enabled)
          define_method(:check_subtask?) { enabled }
        end

        def use_runner? = true
      end

      class Once
        include Legion::Extensions::Helpers::Lex
      end
    end
  end
end

require 'legion/extensions/extinction'
require 'legion/extensions/extinction/actors/protocol_monitor'

RSpec.configure do |config|
  config.example_status_persistence_file_path = '.rspec_status'
  config.disable_monkey_patching!
  config.expect_with(:rspec) { |c| c.syntax = :expect }
end
