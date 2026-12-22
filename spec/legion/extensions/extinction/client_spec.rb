# frozen_string_literal: true

require 'legion/extensions/extinction/client'

RSpec.describe Legion::Extensions::Extinction::Client do
  subject(:client) { described_class.new }

  it 'can be instantiated with no arguments' do
    expect { described_class.new }.not_to raise_error
  end

  it 'accepts keyword opts' do
    c = described_class.new(timeout: 30)
    expect(c.options).to eq(timeout: 30)
    expect(c.options).to be_frozen
    expect(c.settings).not_to have_key(:options)
  end

  it 'inherits the native settings helper and keeps client options separate' do
    expect(client.method(:settings).owner).to eq(Legion::Settings::Helper)
    expect(client.settings).to include(Legion::Extensions::Extinction.default_settings)
    expect(client.options).to eq({})
  end

  it 'includes Runners::Extinction' do
    expect(client).to respond_to(:extinction_status)
    expect(client).to respond_to(:escalate)
    expect(client).to respond_to(:deescalate)
    expect(client).to respond_to(:monitor_protocol)
    expect(client).to respond_to(:archive_agent)
    expect(client).to respond_to(:full_termination)
  end

  it 'resets only its own simulation without exposing a runner reset operation' do
    expect(client.escalate(level: 1, authority: :governance_council, reason: 'fixture')).to include(success: true, simulated: true)
    messages = []
    allow(client.log).to receive(:debug) { |&message| messages << message.call }
    expect(client.reset!).to be_nil
    expect(messages).to include(a_string_including('operation=reset scope=client cached_state=true durable_state=unchanged'))
    expect(client.extinction_status[:state]).to include(current_level: 0, simulated: true)
    expect(Legion::Extensions::Extinction::Runners::Extinction.public_instance_methods(false))
      .to contain_exactly(:escalate, :deescalate, :extinction_status, :monitor_protocol, :archive_agent, :full_termination)
  end

  it 'identifies which client operation the scope check rejected' do
    pinned = described_class.new(agent_id: 'agent-one')
    expect(pinned.log).to receive(:warn).with(a_string_including('operation=archive_agent', 'reason=scope_mismatch'))
    expect(pinned.archive_agent(agent_id: 'agent-two', reason: 'test')).to eq(success: false, reason: :scope_mismatch)
  end
end
