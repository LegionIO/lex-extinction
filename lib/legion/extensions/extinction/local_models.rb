# frozen_string_literal: true

require 'legion/data/local'

# Bind the named models only after Data Local connects and owns the schema.
module Legion
  module Data
    module Model
      module Local
        module Extinction
          autoload :SchemaEntry, 'legion/extensions/extinction/local_models/schema_entry'
          autoload :Transition, 'legion/extensions/extinction/local_models/transition'
          autoload :Archive, 'legion/extensions/extinction/local_models/archive'
        end
      end
    end
  end
end
