# frozen_string_literal: true

require 'legion/data/local'
require 'legion/data/helper'

module Legion
  module Data
    module Model
      module Local
        module Extinction
          extend Legion::Data::Helper

          class Archive < Sequel::Model(local_data_connection).Model(:extinction_archives)
            include Legion::Logging::Helper
            extend Legion::Data::Model::Local
          end
        end
      end
    end
  end
end
