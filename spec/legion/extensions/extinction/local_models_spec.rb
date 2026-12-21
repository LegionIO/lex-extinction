# frozen_string_literal: true

require 'tmpdir'
require 'legion/extensions/extinction/client'
require 'legion/extensions/agentic/defense/extinction/helpers/protocol_state'

RSpec.describe Legion::Data::Model::Local::Extinction do
  let(:gate) { Legion::Extensions::Extinction::Containment }
  let(:agent) { 'isolated-agent' }

  it 'enforces Defense and scoped decisions only in the installation that recorded them' do
    local = Legion::Data::Local.dup
    defense_path = local.registered_migrations.fetch(:extinction)
    local.reset!
    local.register_migrations(name: :extinction, path: defense_path)
    stub_const('Legion::Data::Local', local)

    Dir.mktmpdir do |dir|
      first = File.join(dir, 'first.db')
      local.setup(database: first)
      expect(gate.prepare!).to be(true)
      original = gate.status(agent_id: agent).fetch(:revision)
      defense = Legion::Extensions::Agentic::Defense::Extinction::Helpers::ProtocolState.new
      expect(defense.escalate(level: 2, authority: :governance_council, reason: 'fixture')).to eq(:escalated)
      expect(gate.allowed?(agent_id: agent, capability: :learn)).to be(false)
      expect(defense.deescalate(target_level: 0, authority: :governance_council, reason: 'fixture')).to eq(:deescalated)
      expect(gate.allowed?(agent_id: agent, capability: :learn)).to be(true)
      expect(gate.allowed?(agent_id: agent, capability: :learn, revision: original)).to be(false)

      client = Legion::Extensions::Extinction::Client.new(agent_id: agent)
      expect(client.escalate(level: 1, authority: :governance_council, reason: 'fixture')).to include(success: true)
      expect(client.archive_agent(reason: 'fixture')).to include(success: true)
      saved = gate.status(agent_id: agent)
      local.shutdown
      local.setup(database: File.join(dir, 'second.db'))
      expect(gate.status(agent_id: agent)).to include(available: true, level: 0)
      expect(Legion::Data::Model::Local::Extinction::Archive.on(database: local.connection).count).to eq(0)

      local.shutdown
      local.setup(database: first)
      expect(gate.status(agent_id: agent)).to eq(saved)
      expect(Legion::Data::Model::Local::Extinction::Archive.on(database: local.connection).count).to eq(1)
    ensure
      local.shutdown
    end
  end
end
