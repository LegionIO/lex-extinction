# frozen_string_literal: true

require 'legion/extensions/extinction/client'
require 'tmpdir'

RSpec.describe Legion::Extensions::Extinction::Containment do
  let(:local) { Module.new }
  let(:db) { Sequel.sqlite }
  let(:agent) { 'agent-one' }
  let(:alternate) { 'agent-two' }
  let(:client) { Legion::Extensions::Extinction::Client.new(agent_id: agent) }
  let(:global) { Legion::Extensions::Extinction::Client.new }
  let(:configuration) { Legion::Settings[:extensions][:extinction] }

  around do |example|
    previous = Legion::Settings.loader
    Legion::Settings.loader = Legion::Settings::Loader.new
    example.run
  ensure
    Legion::Settings.loader = previous
  end

  before do |example|
    Legion::Settings.loader.settings[:extensions][:extinction] = example.metadata.fetch(:extinction_settings, {}).dup
    Legion::Settings.get.load_module_settings(extensions: { extinction: Legion::Extensions::Extinction.default_settings })
    database = db
    migrations = {}
    local.define_singleton_method(:connected?) { true }
    local.define_singleton_method(:connection) { database }
    local.define_singleton_method(:registered_migrations) { migrations }
    local.define_singleton_method(:register_migrations) do |name:, path:, **|
      migrations[name] = path
      Sequel::TimestampMigrator.new(connection, path, table: :"schema_migrations_#{name}").run
    end
    stub_const('Legion::Data::Local', local)
    expect(described_class.prepare!).to be(true)
  end

  after { db.disconnect }

  def allowed?(capability:, id: agent, **)
    described_class.allowed?(agent_id: id, capability: capability)
  end

  def revision(id: agent, **)
    described_class.status(agent_id: id).fetch(:revision)
  end

  def stop(level:, target: client, authority: :governance_council, **)
    target.escalate(level: level, authority: authority, reason: 'isolated test')
  end

  def resume(target: client, authority: :governance_council, **)
    target.deescalate(target_level: 0, authority: authority, reason: 'reviewed')
  end

  describe '.allowed_all?' do
    let(:checks) { %i[read learn pursue reason] }

    it 'reads each policy source once, retaining the status and individual decision logs' do
      transitions = Legion::Data::Model::Local::Extinction::Transition
      catalog = Legion::Data::Model::Local::Extinction::SchemaEntry
      allow(transitions).to receive(:latest).and_call_original
      allow(catalog).to receive(:defense_state?).and_call_original
      messages = []
      allow(described_class.log).to receive(:debug) { |&message| messages << message.call }

      expect(described_class.allowed_all?(agent_id: agent, capabilities: checks)).to be(true)
      expect(transitions).to have_received(:latest).with(database: db, scope: Digest::SHA256.hexdigest(agent)).once
      expect(transitions).to have_received(:latest).with(database: db, scope: 'installation').once
      expect(catalog).to have_received(:defense_state?).once
      expect(messages.grep(/operation=check_extinction_status/).size).to eq(1)
      checks.each { |capability| expect(messages).to include(a_string_including("capability=#{capability} decision=allow reason=permitted")) }
    end

    it 'observes the next revocation, release and stale revision without caching authorization' do
      initial = revision
      expect(described_class.allowed_all?(agent_id: agent, capabilities: checks, revision: initial)).to be(true)
      expect(stop(level: 1)).to include(success: true)
      expect(described_class.allowed_all?(agent_id: agent, capabilities: checks)).to be(false)
      expect(described_class.allowed_all?(agent_id: agent, capabilities: %i[read learn])).to be(true)
      expect(described_class.allowed_all?(agent_id: alternate, capabilities: checks)).to be(true)
      expect(resume).to include(success: true)
      expect(described_class.allowed_all?(agent_id: agent, capabilities: checks, revision: initial)).to be(false)
      expect(described_class.allowed_all?(agent_id: agent, capabilities: checks, revision: nil)).to be(false)
      expect(described_class.allowed_all?(agent_id: agent, capabilities: checks)).to be(true)
      expect(stop(level: 2, target: global)).to include(success: true)
      expect(described_class.allowed_all?(agent_id: alternate, capabilities: %i[read learn])).to be(false)
      expect(described_class.allowed?(agent_id: agent, capability: :learn, capabilities: [:read])).to be(false)
    end

    it 'uses one settings snapshot per decision and still logs all denials and permits' do
      levels = configuration[:blocked_at]
      messages = []
      allow(described_class.log).to receive(:debug) { |&message| messages << message.call }
      allow(described_class).to receive(:status).and_wrap_original do |original, **args|
        levels[:read] = 0
        original.call(**args)
      end
      expect(described_class.allowed_all?(agent_id: agent, capabilities: %i[read learn])).to be(true)
      expect(described_class.allowed_all?(agent_id: agent, capabilities: %i[read learn])).to be(false)
      expect(messages).to include(a_string_including('capability=read decision=deny reason=blocked_at_level', 'threshold=0'))
      expect(messages.grep(/capability=learn decision=allow/).size).to eq(2)
    end

    it 'denies invalid lists and malformed settings before accessing storage' do
      expect(described_class).not_to receive(:status)
      [nil, :read, 'read', {}, [], [nil], [false], ['read'], [:other], %i[read other], %i[learn learn], [:mesh] * 6].each do |invalid|
        expect(described_class.allowed_all?(agent_id: agent, capabilities: invalid)).to be(false)
      end
      broken = configuration[:blocked_at].except(:read).merge(other: 1)
      broken.default = 1
      configuration[:blocked_at] = broken
      expect(described_class.allowed_all?(agent_id: agent, capabilities: checks)).to be(false)
    end

    it 'rejects invalid owners, reports a storage failure once and propagates programming errors' do
      expect(described_class.allowed_all?(agent_id: nil, capabilities: checks)).to be(false)
      failure = IOError.new('connection lost')
      allow(local).to receive(:connection).and_raise(failure)
      expect(described_class).to receive(:handle_exception).once.with(equal(failure), level: :warn, operation: :check_extinction_status, agent_id: agent)
      expect(described_class.allowed_all?(agent_id: agent, capabilities: checks)).to be(false)
      allow(local).to receive(:connection).and_raise(NoMethodError, 'invalid call')
      expect { described_class.allowed_all?(agent_id: agent, capabilities: checks) }.to raise_error(NoMethodError, /invalid call/)
    end
  end

  it 'distinguishes a permitted read, a blocked level and a stale revision in the GAIA gate' do
    messages = []
    allow(described_class.log).to receive(:debug) { |&message| messages << message.call }
    original = revision
    expect(allowed?(capability: :read)).to be(true)
    expect(stop(level: 2)).to include(success: true)
    expect(allowed?(capability: :learn)).to be(false)
    expect(described_class.allowed?(agent_id: agent, capability: :read, revision: original)).to be(false)
    expect(messages).to include(a_string_including('capability=read decision=allow reason=permitted'),
                                a_string_including('capability=learn decision=deny reason=blocked_at_level level=2 threshold=2'),
                                a_string_including('capability=read decision=deny reason=stale_revision', "revision=#{revision}"),
                                a_string_including('operation=check_extinction_status', 'duration_ms='))
  end

  it 'identifies the transition and warns when the monitor detects a stale protocol' do
    allow(client.log).to receive(:info)
    allow(client.log).to receive(:warn)
    expect(stop(level: 1)).to include(success: true)
    expect(client.log).to have_received(:info).with(a_string_including('operation=escalate', 'from=0 to=1', 'simulated=false', 'duration_ms='))
    old = (Time.now.utc - ((configuration[:stale_threshold_hours] + 1) * 3600)).iso8601
    Legion::Data::Model::Local::Extinction::Transition.on(database: db).update(occurred_at: old)
    expect(client.monitor_protocol).to include(success: true, stale: true)
    expect(client.log).to have_received(:warn).with(a_string_including('operation=monitor_protocol', 'status=stale', "last_change=#{old}", 'duration_ms='))
  end

  it 'selects the extinction monitor through the Every runner path' do
    monitor = Legion::Extensions::Extinction::Actor::ProtocolMonitor.allocate
    expect(monitor.use_runner?).to be(true)
    expect(monitor.check_subtask?).to be(false)
    expect(monitor.runner_class).to eq(Legion::Extensions::Extinction::Runners::Extinction)
    expect(monitor.function).to eq(:monitor_protocol)
    expect(monitor.runner_class.public_send(monitor.function)).to include(success: true, stale: false)
  end

  it 'reads the registered monitor interval and its host override' do
    monitor = Legion::Extensions::Extinction::Actor::ProtocolMonitor.allocate
    expect(monitor.time).to eq(300)
    configuration[:monitor_interval] = 45
    expect(monitor.time).to eq(45)
  end

  it 'uses registered defaults, partial overrides and live settings after a loader reload' do
    replacement = Legion::Settings::Loader.new
    allow(replacement).to receive(:load_dns_bootstrap)
    allow(Legion::Settings::Loader).to receive(:new).and_return(replacement)
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'settings.json')
      values = { monitor_interval: 17, archive_on_escalate: false, blocked_at: { read: 0 } }
      File.write(path, Legion::JSON.dump({ extensions: { extinction: values } }))
      Legion::Settings.get.load_file(path)
      Legion::Settings.reload!
      expect(client.settings[:archive_on_escalate]).to be(false)
      expect(Legion::Extensions::Extinction::Actor::ProtocolMonitor.allocate.time).to eq(17)
      expect(allowed?(capability: :read)).to be(false)
      expect(allowed?(capability: :learn)).to be(true)
      expect(stop(level: 3, authority: :council_plus_executive)).to include(success: true)
      expect(Legion::Data::Model::Local::Extinction::Archive.on(database: db).count).to eq(0)
    end
  end

  it 'applies stricter capability settings without replacing defaults or changing durable decisions' do
    first = revision
    Legion::Settings.with_overlay(extensions: { extinction: { blocked_at: { reason: 0, read: 1 } } }) do
      expect(allowed?(capability: :reason)).to be(false)
      expect(allowed?(capability: :mesh)).to be(true)
      expect(allowed?(capability: :read)).to be(true)
      expect(revision).to eq(first)

      expect(stop(level: 1)).to include(success: true)
      expect(allowed?(capability: :mesh)).to be(false)
      expect(allowed?(capability: :learn)).to be(true)
      expect(allowed?(capability: :read)).to be(false)
      expect(described_class.allowed?(agent_id: agent, capability: :read, blocked_at: { read: 3 })).to be(false)
      expect(allowed?(capability: :read, id: alternate)).to be(true)
    end
    expect(configuration).to eq(Legion::Extensions::Extinction.default_settings)
    expect(allowed?(capability: :read)).to be(true)
    expect(allowed?(capability: :reason)).to be(false)
  end

  it 'denies malformed capability policies and attempts to weaken any fixed protection' do
    [nil, [], { mesh: 2 }, { reason: 2 }, { pursue: 2 }, { learn: 3 }, { read: 4 }, { read: '1' },
     { learn: -1 }, { read: 1.5 }, { erase: 0 }].each do |invalid|
      Legion::Settings.with_overlay(extensions: { extinction: { blocked_at: invalid } }) do
        expect(allowed?(capability: :read)).to be(false)
        expect(allowed?(capability: :mesh)).to be(false)
      end
    end
    expect(Legion::Data::Model::Local::Extinction::Transition.on(database: db).count).to eq(0)
  end

  it 'gives each host an independent copy of the capability thresholds' do
    Legion::Extensions::Extinction.default_settings[:blocked_at][:learn] = 0
    expect(Legion::Extensions::Extinction.default_settings[:blocked_at][:learn]).to eq(2)
    expect(allowed?(capability: :learn)).to be(true)
  end

  it 'allows earlier auto-archiving without moving the authority boundary', extinction_settings: { archive_from_level: 2 } do
    expect(stop(level: 1)).to include(success: true)
    expect(Legion::Data::Model::Local::Extinction::Archive.on(database: db).count).to eq(0)
    expect(stop(level: 2)).to include(success: true)
    snapshot = Legion::Data::Model::Local::Extinction::Archive.on(database: db).get(:snapshot)
    expect(Legion::JSON.load(snapshot)).to include(level: 2)
    expect(stop(level: 3)).to include(success: false, reason: :insufficient_authority)
    expect(Legion::Data::Model::Local::Extinction::Archive.on(database: db).select_map(:snapshot)).to eq([snapshot])
  end

  it 'keeps installation archives separate from a named agent called self', extinction_settings: { archive_from_level: 1 } do
    named = Legion::Extensions::Extinction::Client.new(agent_id: 'self')
    expect(stop(level: 2, target: named)).to include(success: true)
    expect(stop(level: 1, target: global)).to include(success: true)
    rows = Legion::Data::Model::Local::Extinction::Archive.on(database: db).order(:id).all
    expect(rows.map { |row| row[:scope] }.uniq.size).to eq(2)
    expect(rows.map { |row| Legion::JSON.load(row[:snapshot])[:level] }).to eq([2, 1])
  end

  it 'rejects malformed follow-up policies before any transition, archive or termination' do
    [{ archive_from_level: 4 }, { archive_from_level: 0 }, { archive_from_level: '1' }, { archive_on_escalate: 'false' }].each do |invalid|
      Legion::Settings.with_overlay(extensions: { extinction: invalid }) do
        expect(stop(level: 1)).to eq(success: false, reason: :invalid_settings)
      end
    end
    [{ governance_required: nil }, { archive_from_level: 4 }, { max_history: 0 }].each do |invalid|
      Legion::Settings.with_overlay(extensions: { extinction: invalid }) do
        result = global.full_termination(agent_id: agent, authority: :physical_keyholders, reason: 'isolated test')
        expect(result).to eq(success: false, reason: :invalid_settings)
      end
    end
    expect(Legion::Data::Model::Local::Extinction::Transition.on(database: db).count).to eq(0)
    expect(Legion::Data::Model::Local::Extinction::Archive.on(database: db).count).to eq(0)
  end

  it 'reads a fractional monitor cadence and applies the live staleness threshold to existing history' do
    configuration.merge!(monitor_interval: 0.25, stale_threshold_hours: 0.5)
    expect(Legion::Extensions::Extinction::Actor::ProtocolMonitor.allocate.time).to eq(0.25)
    expect(stop(level: 1)).to include(success: true)
    Legion::Data::Model::Local::Extinction::Transition.on(database: db).update(occurred_at: (Time.now.utc - 3600).iso8601)
    expect(client.monitor_protocol).to include(success: true, stale: true)
    configuration[:stale_threshold_hours] = 2
    expect(client.monitor_protocol).to include(success: true, stale: false)
  end

  it 'rejects invalid cadence and staleness values, including nonfinite numbers' do
    monitor = Legion::Extensions::Extinction::Actor::ProtocolMonitor.allocate
    [nil, '30', false, 0, -1, Float::NAN, Float::INFINITY].each do |invalid|
      configuration.merge!(monitor_interval: invalid, stale_threshold_hours: invalid)
      expect { monitor.time }.to raise_error(ArgumentError, /monitor_interval/)
      expect(client.monitor_protocol).to eq(success: false, reason: :invalid_settings)
    end
  end

  it 'reports corrupt recorded times with their original stack and keeps applying containment' do
    expect(stop(level: 2)).to include(success: true)
    invalid = ['private malformed timestamp', '2026-02-31T00:00:00Z', Sequel.blob("\xFF".b)]
    expect(client).to receive(:handle_exception).exactly(invalid.length).times.with(
      an_instance_of(ArgumentError), level: :warn, operation: :monitor_protocol
    ) do |report, **|
      expect(report.backtrace).to include(a_string_including('transition_time'))
    end
    invalid.each do |value|
      Legion::Data::Model::Local::Extinction::Transition.on(database: db).update(occurred_at: value)
      expect(client.monitor_protocol).to eq(success: false, reason: :invalid_timestamp)
      expect(allowed?(capability: :learn)).to be(false)
    end

    Legion::Data::Model::Local::Extinction::Transition.on(database: db).update(occurred_at: Time.now.utc.iso8601(6))
    expect(client.monitor_protocol).to include(success: true, stale: false)
  end

  it 'propagates argument errors outside timestamp parsing' do
    allow(local).to receive(:connection).and_raise(ArgumentError, 'invalid call')
    expect { client.monitor_protocol }.to raise_error(ArgumentError, 'invalid call')
  end

  it 'reads settings before host discovery and keeps client options private', extinction_settings: { archive_on_escalate: false } do
    expect(client.segments).to eq([:extinction])
    expect(client.settings).to include(archive_on_escalate: false)
    expect(client.options).to eq(agent_id: agent)
    expect(client.settings).not_to have_key(:options)
    expect(stop(level: 3, authority: :council_plus_executive)).to include(success: true)
    expect(Legion::Data::Model::Local::Extinction::Archive.on(database: db).count).to eq(0)
    expect(configuration).to include(archive_on_escalate: false)
    expect(configuration).not_to have_key(:options)
  end

  it 'does not announce a transition if SQLite ignores the write' do
    db.run('CREATE TRIGGER skip_insert BEFORE INSERT ON extinction_transitions BEGIN SELECT RAISE(IGNORE); END')
    expect(client).not_to receive(:emit_escalation_event)
    expect(client).not_to receive(:record_audit)
    expect(stop(level: 2)).to include(success: false, reason: :storage_unavailable)
    expect(Legion::Data::Model::Local::Extinction::Transition.on(database: db).count).to eq(0)
  end

  it 'rejects a silently ignored archive before escalation or any effect' do
    db.run('CREATE TRIGGER skip_archive BEFORE INSERT ON extinction_archives BEGIN SELECT RAISE(IGNORE); END')
    expect(global).not_to receive(:escalate)
    expect(global).not_to receive(:record_audit)
    expect(global.full_termination(agent_id: agent, authority: :physical_keyholders, reason: 'test'))
      .to eq(success: false, reason: :storage_unavailable)
    expect(Legion::Data::Model::Local::Extinction::Archive.on(database: db).count).to eq(0)
  end

  it 'uses the keyword event bus and audit writer contracts for both scopes' do
    events = []
    bus = Module.new
    bus.define_singleton_method(:emit) { |name, **payload| events << [name, payload] }
    stub_const('Legion::Events', bus)
    recorded = []
    audit = Module.new
    audit.define_singleton_method(:record) do |event_type:, principal_id:, action:, resource:, source:, detail:|
      recorded << [event_type, principal_id, action, resource, source, detail]
    end
    stub_const('Legion::Audit', audit)

    expect(stop(level: 1)).to include(success: true)
    expect(resume).to include(success: true)
    expect(stop(level: 1, target: global)).to include(success: true)
    expect(resume(target: global)).to include(success: true)
    expect(events.map(&:first)).to eq(%w[extinction.agent.escalated extinction.agent.deescalated extinction.level_1
                                         extinction.escalated extinction.deescalated])
    expect(events.first.last).to include(agent_id: agent, level: 1)
    expect(events.last.last).not_to have_key(:agent_id)
    expect(recorded.map { |row| row[2] }).to eq(%w[escalate deescalate escalate deescalate])
    expect(recorded.first).to match(['lifecycle_transition', 'extinction', 'escalate', 'extinction/protocol', 'system',
                                     hash_including(agent_id: agent, level: 1)])
  end

  it 'checks the stricter authority before requesting governance or recording an archive' do
    expect(global).not_to receive(:governance_check)
    expect(global).not_to receive(:archive_agent)
    expect(global.full_termination(agent_id: agent, authority: :governance_council, reason: 'test'))
      .to include(success: false, reason: :insufficient_authority, required: :physical_keyholders)
  end

  it 'honors the Social governance decision before writing a termination archive' do
    governance = Class.new do
      def validate_action(layer:, action:, **)
        raise ArgumentError unless layer == :human_deliberation && action == 'extinction_escalate_4'

        { allowed: false, reason: :requires_human_approval }
      end
    end
    stub_const('Legion::Extensions::Agentic::Social::Governance::Client', governance)
    expect(global).not_to receive(:archive_agent)
    expect(global.full_termination(agent_id: agent, authority: :physical_keyholders, reason: 'test'))
      .to eq(success: false, reason: :governance_blocked, details: :requires_human_approval)
  end

  it 'passes the storage exception, stack and cause to the native handler and keeps access denied' do
    failure = IOError.new('database unavailable')
    failure.set_backtrace(['adapter.rb:42'])
    cause = RuntimeError.new('connection closed')
    allow(local).to receive(:connection) { raise failure, cause: cause }
    expect(described_class).to receive(:handle_exception).with(
      equal(failure), level: :warn, operation: :check_extinction_status, agent_id: agent
    ) do |report, **|
      expect(report.cause).to equal(cause)
      expect(report.backtrace).to eq(['adapter.rb:42'])
    end
    expect(allowed?(capability: :read)).to be(false)
  end

  it 'propagates programming errors from the database' do
    allow(local).to receive(:connection).and_raise(NoMethodError, 'invalid call')
    expect { described_class.status(agent_id: agent) }.to raise_error(NoMethodError, /invalid call/)
  end

  [FrozenError, KeyError].each do |error_type|
    it "propagates #{error_type} from a host notification" do
      events = Module.new
      stub_const('Legion::Events', events)
      allow(events).to receive(:emit).and_raise(error_type, 'invalid notification')
      expect { stop(level: 1) }.to raise_error(error_type, 'invalid notification')
    end
  end

  it 'reports the original notification failure with its event and agent' do
    events = Module.new
    stub_const('Legion::Events', events)
    failure = IOError.new('notification interrupted')
    allow(events).to receive(:emit) { raise failure }
    expect(client).to receive(:handle_exception).with(
      equal(failure), level: :warn, operation: :emit_escalation_event, agent_id: agent, event: 'extinction.agent.escalated'
    ) do |report, **|
      expect(report.backtrace).to include(a_string_including(__FILE__))
    end
    expect(stop(level: 1)).to include(success: true)
  end

  it 'preserves existing restrictions when the configured retention limit is invalid' do
    expect(stop(level: 2)).to include(success: true)
    stopped = revision
    [0, 501, nil, '2', 1.5].each do |invalid|
      configuration[:max_history] = invalid
      expect(resume).to include(success: false, reason: :storage_unavailable)
      expect(allowed?(capability: :learn)).to be(false)
      expect(revision).to eq(stopped)
    end
  end

  it 'neither writes nor invokes side effects when consulting the policy' do
    expect(described_class.prepare!).to be(true)
    expect(Legion::Data::Model::Local::Extinction::Transition.on(database: db).count).to eq(0)
    expect(described_class.status(agent_id: agent)).to include(available: true, level: 0, reason: :normal)
    %i[mesh reason pursue learn read].each { |event| expect(allowed?(capability: event)).to be(true) }
    expect(Legion::Data::Model::Local::Extinction::Transition.on(database: db).count).to eq(0)
  end

  it 'rejects missing scopes, ambiguous identities and unknown capabilities' do
    [nil, '', 'anonymous', :unknown, 7, 'x' * 513].each do |id|
      expect(allowed?(capability: :learn, id: id)).to be(false)
    end
    expect(allowed?(capability: 'learn')).to be(false)
    expect(allowed?(capability: :erase)).to be(false)
    expect(allowed?(capability: :command)).to be(false)
  end

  it 'rejects malformed scopes before storage, governance or other side effects' do
    expect(local).not_to receive(:connected?)
    expect(global).not_to receive(:governance_check)
    rejected = { success: false, reason: :invalid_agent }
    ['', ' anonymous ', :unknown, false, 'x' * 513, "\xFF".b].each do |id|
      bound = Legion::Extensions::Extinction::Client.new(agent_id: id)
      expect(stop(level: 1, target: bound)).to eq(rejected)
      expect(resume(target: bound)).to eq(rejected)
      expect(bound.extinction_status).to eq(rejected)
      expect(bound.monitor_protocol).to eq(rejected)
      expect(bound.archive_agent(reason: 'test')).to eq(rejected)
      expect(global.archive_agent(agent_id: id, reason: 'test')).to eq(rejected)
      expect(global.full_termination(agent_id: id, authority: :physical_keyholders, reason: 'test')).to eq(rejected)
      expect(Legion::Extensions::Extinction::Runners::Extinction.extinction_status(agent_id: id)).to eq(rejected)
    end
    expect(Legion::Data::Model::Local::Extinction::Transition.on(database: db).count).to eq(0)
    expect(Legion::Data::Model::Local::Extinction::Archive.on(database: db).count).to eq(0)
  end

  it 'uses the effective policy of each requested agent for durable archives' do
    expect(stop(level: 1, target: global)).to include(success: true)
    expect(stop(level: 2)).to include(success: true)
    expect(client.archive_agent(reason: 'bound')[:archive]).to include(agent_id: agent, level: 2)
    expect(global.archive_agent(agent_id: agent, reason: 'named')[:archive]).to include(agent_id: agent, level: 2)
    expect(global.archive_agent(agent_id: alternate, reason: 'other')[:archive]).to include(agent_id: alternate, level: 1)
    expect(client.archive_agent(agent_id: alternate, reason: 'other')).to eq(success: false, reason: :scope_mismatch)
    expect(Legion::Data::Model::Local::Extinction::Archive.on(database: db).count).to eq(3)
  end

  it 'refuses to report a durable archive after a disconnect between the policy read and the write' do
    allow(local).to receive(:connected?).and_return(true, false)
    expect(client).not_to receive(:record_audit)
    expect(client.archive_agent(reason: 'disconnect')).to eq(success: false, reason: :storage_unavailable)
    expect(Legion::Data::Model::Local::Extinction::Archive.on(database: db).count).to eq(0)
  end

  it 'keeps an isolated offline simulation away from effects and the durable decision' do
    allow(local).to receive(:connected?).and_return(false)
    allow(global).to receive(:enforce_escalation_effects)
    allow(global).to receive(:emit_escalation_event)
    allow(global).to receive(:record_audit)
    expect(stop(level: 1, target: global)).to include(success: true, simulated: true)
    expect(global).not_to have_received(:enforce_escalation_effects)
    expect(global).not_to have_received(:emit_escalation_event)
    expect(global).not_to have_received(:record_audit)
    expect(allowed?(capability: :learn)).to be(false)
    unavailable = { success: false, reason: :storage_unavailable }
    expect(client.archive_agent(reason: 'offline')).to eq(unavailable)
    expect(global.archive_agent(agent_id: agent, reason: 'offline')).to eq(unavailable)
    expect(Legion::Extensions::Extinction::Runners::Extinction.archive_agent(agent_id: agent, reason: 'offline')).to eq(unavailable)
    expect(Legion::Data::Model::Local::Extinction::Archive.on(database: db).count).to eq(0)
    allow(local).to receive(:connected?).and_return(true)
    expect(global.extinction_status).to include(success: false)
    expect(Legion::Data::Model::Local::Extinction::Transition.on(database: db).count).to eq(0)
  end

  it 'refuses the standalone fallback in a host without Data Local' do
    stub_const('Legion::Extensions::Core', Module.new)
    allow(local).to receive(:connected?).and_return(false)
    expect(stop(level: 2, target: global)).to include(success: false, reason: :storage_unavailable)
    expect(global.extinction_status).to include(success: false, reason: :storage_unavailable)
    expect(stop(level: 2)).to include(success: false, reason: :storage_unavailable)
  end

  it 'invalidates a delayed result after suspension and resumption of its own agent', extinction_settings: { max_history: 1 } do
    first = revision
    other = revision(id: alternate)
    expect(described_class.allowed?(agent_id: agent, capability: :reason, revision: first)).to be(true)
    expect(described_class.allowed?(agent_id: agent, capability: :reason, revision: nil)).to be(false)
    expect(described_class.allowed?(agent_id: agent, capability: :reason, revision: other)).to be(false)
    expect(stop(level: 2)).to include(success: true)
    stopped = revision
    expect(stopped).to be > first
    expect(resume).to include(success: true)
    expect(revision).to be > stopped
    expect(allowed?(capability: :reason)).to be(true)
    expect(described_class.allowed?(agent_id: agent, capability: :reason, revision: first)).to be(false)
    expect(revision(id: alternate)).to eq(other)
    expect(stop(level: 1, target: global)).to include(success: true)
    expect(resume(target: global)).to include(success: true)
    expect(revision(id: alternate)).to be > other
  end

  it 'detects a Defense pause and release even with an identical final state' do
    db.create_table(:extinction_state) do
      primary_key :id
      Integer :current_level
      TrueClass :active
      Integer :revision
    end
    require 'legion/extensions/agentic/defense/extinction/local_models/state'
    rows = Legion::Data::Model::Local::Extinction::State.on(database: db)
    rows.insert(id: 1, current_level: 0, active: false, revision: 2)
    first = revision
    expect(described_class.allowed_all?(agent_id: agent, capabilities: %i[read reason], revision: first)).to be(true)
    rows.update(revision: 4)
    expect(described_class.allowed_all?(agent_id: agent, capabilities: %i[read reason], revision: first)).to be(false)
    expect(revision).to be > first
    expect(described_class.allowed?(agent_id: agent, capability: :reason, revision: first)).to be(false)
    rows.update(revision: -1)
    expect(allowed?(capability: :read)).to be(false)
    rows.update(revision: 'corrupt')
    expect(allowed?(capability: :read)).to be(false)
  end

  %i[schema_migrations_extinction SCHEMA_MIGRATIONS_Extinction].each do |marker|
    it "denies a missing Defense table when the #{marker} migration marker exists" do
      db.create_table(marker) { String :filename }
      expect(allowed?(capability: :reason)).to be(false)
    end
  end

  it 'matches only the two Defense names and leaves an absent Defense installation alone' do
    db.create_table(:extinctionXstate) { primary_key :id }
    db.create_table(:schema_migrations_extinction_backup) { String :filename }
    expect(db).not_to receive(:tables)
    expect(described_class.status(agent_id: agent)).to include(available: true, level: 0)
  end

  it 'enforces mixed-case Defense state and denies a temporary table masking that stop' do
    db.create_table(:Extinction_STATE) do
      primary_key :id
      Integer :current_level
      TrueClass :active
    end
    require 'legion/extensions/agentic/defense/extinction/local_models/state'
    Legion::Data::Model::Local::Extinction::State.on(database: db).insert(id: 1, current_level: 2, active: true)
    expect(described_class.status(agent_id: agent)).to include(available: true, level: 2)
    expect(allowed?(capability: :learn)).to be(false)

    db.create_table(:EXTINCTION_state, temp: true) do
      primary_key :id
      Integer :current_level
      TrueClass :active
    end
    expect(described_class.status(agent_id: agent)).to include(available: false, reason: :unavailable)
    expect(allowed?(capability: :read)).to be(false)
  end

  it 'denies a view in place of the Defense table even without a migration marker' do
    db.create_view(:EXTINCTION_STATE, 'SELECT 1 AS id, 0 AS current_level, 0 AS active')
    expect(described_class.status(agent_id: agent)).to include(available: false, reason: :unavailable)
  end

  it 'denies a temporary view using the migration marker name' do
    db.run('CREATE TEMP VIEW Schema_Migrations_Extinction AS SELECT 1 AS filename')
    expect(allowed?(capability: :read)).to be(false)
  end

  it 'does not accept an ordinary table posing as the schema catalog' do
    db.create_table(:pragma_table_list) do
      String :schema
      String :name
      String :type
    end
    expect(described_class.status(agent_id: agent)).to include(available: false, reason: :unavailable)
  end

  it 'denies a persisted Defense installation when its optional model is unavailable' do
    db.create_table(:extinction_state) { primary_key :id }
    stub_const('Legion::Extensions::Extinction::Helpers::ProtocolStore::DEFENSE_MODEL', 'uninstalled/defense/model')
    expect(described_class.status(agent_id: agent)).to include(available: false, reason: :unavailable)
    expect(allowed?(capability: :read)).to be(false)
  end

  it 'uses an earlier Defense schema’s history until its revision counter is installed' do
    db.create_table(:extinction_state) do
      primary_key :id
      Integer :current_level
      TrueClass :active
      String :history
      DateTime :updated_at
    end
    require 'legion/extensions/agentic/defense/extinction/local_models/state'
    rows = Legion::Data::Model::Local::Extinction::State.on(database: db)
    rows.insert(id: 1, current_level: 0, active: false, history: '[]')
    first = revision
    rows.update(history: '[{"level":2},{"level":0}]')
    expect(allowed?(capability: :reason)).to be(true)
    expect(described_class.allowed?(agent_id: agent, capability: :reason, revision: first)).to be(false)
  end

  it 'keeps isolated clients and the framework runner synchronized for one agent' do
    observer = Legion::Extensions::Extinction::Client.new(agent_id: agent)
    expect(observer.extinction_status[:state][:current_level]).to eq(0)
    expect(stop(level: 1)).to include(success: true)
    expect(allowed?(capability: :mesh)).to be(false)
    expect(allowed?(capability: :reason)).to be(false)
    expect(allowed?(capability: :pursue)).to be(false)
    expect(allowed?(capability: :learn)).to be(true)
    expect(allowed?(capability: :read)).to be(true)
    expect(allowed?(capability: :pursue, id: alternate)).to be(true)
    expect(observer.monitor_protocol[:state][:current_level]).to eq(1)
    expect(stop(level: 2, target: observer)).to include(success: true, previous_level: 1)
    expect(allowed?(capability: :learn)).to be(false)
    expect(allowed?(capability: :read)).to be(true)
    status = Legion::Extensions::Extinction::Runners::Extinction.extinction_status(agent_id: agent)
    expect(status[:state]).to include(current_level: 2, history_count: 2)
    expect(resume).to include(success: true, previous_level: 2)
    expect(allowed?(capability: :reason)).to be(true)
  end

  it 'honors the stricter of installation and agent protocols with independent release' do
    expect(stop(level: 2, target: global)).to include(success: true)
    expect(stop(level: 3, authority: :council_plus_executive)).to include(success: true)
    archive = Legion::JSON.load(Legion::Data::Model::Local::Extinction::Archive.on(database: db).get(:snapshot))
    expect(archive).to include(level: 3)
    expect(archive).not_to have_key(:agent_id)
    expect(allowed?(capability: :read)).to be(false)
    expect(allowed?(capability: :read, id: alternate)).to be(true)
    expect(allowed?(capability: :learn, id: alternate)).to be(false)
    expect(resume).to include(success: false, reason: :insufficient_authority)
    expect(resume(authority: :council_plus_executive)).to include(success: true)
    expect(allowed?(capability: :read)).to be(true)
    expect(allowed?(capability: :learn)).to be(false)
    expect(resume(target: global)).to include(success: true)
    expect(allowed?(capability: :learn)).to be(true)
  end

  it 'rejects unverified escalations and forbids agent requests to trigger a global eraser' do
    expect(stop(level: 3)).to include(success: false, reason: :insufficient_authority)
    expect(stop(level: 4, authority: :physical_keyholders)).to include(success: false, reason: :installation_only)
    expect(client.full_termination(authority: :physical_keyholders, reason: 'test')).to eq(success: false, reason: :installation_only)
    expect(Legion::Data::Model::Local::Extinction::Transition.on(database: db).count).to eq(0)
  end

  context 'when the installation reaches irreversible containment' do
    before do
      stub_const('Legion::Extensions::Privatecore', Module.new)
      allow(global.log).to receive(:warn)
      allow(global.log).to receive(:error)
      allow(global).to receive(:record_audit)
    end

    def install_test_client(&erase)
      stub_const('Legion::Extensions::Privatecore::Runners::Privatecore', Module.new)
      provider = Class.new
      provider.define_method(:full_erasure, &erase) if erase
      stub_const('Legion::Extensions::Privatecore::Client', provider)
    end

    def terminate_installation
      global.full_termination(agent_id: agent, authority: :physical_keyholders, reason: 'test')
    end

    def installation_receipt
      {
        success: true, status: :completed, durable: true, erased: true,
        scope: :installation, agent_id: 'self', receipt_id: '7f435017-1e4e-4074-a4ae-9392a375df81'
      }
    end

    it 'refuses to escalate on a different live database from the archived installation' do
      other = Sequel.sqlite
      allow(global).to receive(:archive_agent).and_wrap_original do |original, **args|
        original.call(**args).tap do
          allow(local).to receive(:connection).and_return(other)
          expect(described_class.prepare!).to be(true)
        end
      end
      expect(global).not_to receive(:enforce_escalation_effects)
      expect(terminate_installation).to eq(success: false, reason: :storage_unavailable)
      expect(Legion::Data::Model::Local::Extinction::Archive.on(database: db).count).to eq(1)
      expect(Legion::Data::Model::Local::Extinction::Archive.on(database: other).count).to eq(0)
      expect(Legion::Data::Model::Local::Extinction::Transition.on(database: other).count).to eq(0)
    ensure
      other&.disconnect
    end

    [false, true].each do |connected|
      it "stops if Data Local changes from connected=#{connected} after the archive" do
        allow(local).to receive(:connected?).and_return(connected)
        allow(global).to receive(:archive_agent).and_wrap_original do |original, **args|
          original.call(**args).tap { allow(local).to receive(:connected?).and_return(!connected) }
        end
        expect(global).not_to receive(:enforce_escalation_effects)
        result = global.full_termination(agent_id: connected ? agent : nil, authority: :physical_keyholders, reason: 'test')
        expect(result).to eq(success: false, reason: :storage_unavailable)
        expect(Legion::Data::Model::Local::Extinction::Transition.on(database: db).count).to eq(0)
        expect(Legion::Data::Model::Local::Extinction::Archive.on(database: db).count).to eq(connected ? 1 : 0)
      end
    end

    it 'distinguishes a committed level from erasure when the optional extension is absent' do
      hide_const('Legion::Extensions::Privatecore')
      expect(stop(level: 4, target: global, authority: :physical_keyholders)).to include(success: true, current_level: 4, erasure: :unavailable)
      expect(global.log).to have_received(:warn).with('[extinction] privatecore erasure unavailable')
      expect(global.log).not_to have_received(:warn).with(/confirmed|complete/)
      expect(allowed?(capability: :read)).to be(false)
    end

    it 'preserves containment without claiming termination if the optional client has no public eraser' do
      install_test_client
      result = terminate_installation
      expect(result).to eq(success: false, reason: :erasure_unconfirmed, erasure: :unavailable, previous_level: 0, current_level: 4)
      expect(global).not_to have_received(:record_audit).with(action: :full_termination, details: anything)
      expect(resume(target: global, authority: :physical_keyholders)).to eq(success: false, reason: :not_reversible)
    end

    [nil, false, true, 0, { success: true }, { success: true, count: 0 }, { success: true, durable: false, erased: false },
     { success: false, error: 'private failure' }, { success: true, simulated: true }, { success: true, queued: true }].each do |response|
      it "does not report completion for a privatecore response of #{response.inspect}" do
        install_test_client { |**| response }
        expect(terminate_installation).to eq(success: false, reason: :erasure_unconfirmed, erasure: :unconfirmed, previous_level: 0, current_level: 4)
        expect(global.log).to have_received(:error).with('[extinction] privatecore did not confirm erasure')
        expect(global.log).not_to have_received(:warn).with(/confirmed|complete/)
        expect(global).not_to have_received(:record_audit).with(action: :full_termination, details: anything)
        expect(allowed?(capability: :read)).to be(false)
      end
    end

    it 'rejects incomplete, contradictory or misdirected provider receipts' do
      receipt = installation_receipt
      invalid = receipt.keys.map { |key| receipt.except(key) }
      [
        { status: :pending }, { scope: :agent }, { agent_id: agent }, { success: 1 }, { durable: 'true' },
        { erased: false }, { durable: false }, { error: 'failed' }, { partial: true }, { simulated: true },
        { skipped: true }, { queued: true }, { 'erased' => false }, { 'scope' => 'person' }
      ].each { |changes| invalid << receipt.merge(changes) }
      invalid << receipt.except(:receipt_id).tap { |row| row.default = receipt[:receipt_id] }
      [nil, 42, [], {}, '', ' ', 'short', 'invalid receipt content', "receipt-0000000000\n", 'a' * 129].each do |id|
        invalid << receipt.merge(receipt_id: id)
      end
      invalid.each { |reply| expect(global.send(:erasure_confirmed?, reply)).to be(false) }
    end

    it 'keeps the irreversible stop and declines termination for a contradictory receipt' do
      reply = installation_receipt.merge(partial: true)
      install_test_client { |**| reply }
      expect(terminate_installation).to include(success: false, reason: :erasure_unconfirmed, erasure: :unconfirmed, current_level: 4)
      expect(global).not_to have_received(:record_audit).with(action: :full_termination, details: anything)
      expect(resume(target: global, authority: :physical_keyholders)).to eq(success: false, reason: :not_reversible)
    end

    [RuntimeError, IOError, NoMethodError].each do |error_type|
      it "reports and propagates the same #{error_type} without rolling back containment" do
        failure = error_type.new('erasure failed')
        cause = RuntimeError.new('provider unavailable')
        install_test_client { |**| raise failure, cause: cause }
        expect(global).to receive(:handle_exception).with(
          equal(failure), level: :error, handled: false, operation: :trigger_cryptographic_erasure
        ) do |report, **|
          expect(report.cause).to equal(cause)
          expect(report.backtrace).to include(a_string_including(__FILE__))
        end
        expect { terminate_installation }.to raise_error(error_type) { |error| expect(error).to equal(failure) }
        expect(global.log).not_to have_received(:warn).with(/confirmed|complete/)
        expect(global.extinction_status[:state]).to include(current_level: 4, reversible: false)
        expect(allowed?(capability: :read)).to be(false)
      end
    end

    it 'reports termination only after one complete, durable installation receipt from the existing provider' do
      calls = []
      receipt = installation_receipt
      install_test_client do |**args|
        calls << args
        receipt
      end
      result = terminate_installation
      expect(result).to include(success: true, erasure: :confirmed, terminated_at: a_kind_of(String))
      expect(result).not_to have_key(:receipt_id)
      expect(calls).to eq([{ traces: [], agent_id: 'self' }])
      expect(global.log).to have_received(:warn).with('[extinction] privatecore confirmed erasure')
      expect(global).to have_received(:record_audit).with(action: :full_termination, details: anything)
    end
  end

  it 'pins the client scope even when a caller retains and mutates the original identifier' do
    supplied = agent.dup
    pinned = Legion::Extensions::Extinction::Client.new(agent_id: supplied)
    supplied.replace(alternate)
    expect(stop(level: 2, target: pinned)).to include(success: true)
    expect(allowed?(capability: :learn)).to be(false)
    expect(allowed?(capability: :learn, id: alternate)).to be(true)
    expect(pinned.extinction_status(agent_id: alternate)).to eq(success: false, reason: :scope_mismatch)
    result = pinned.escalate(agent_id: nil, level: 1, authority: :governance_council, reason: 'wrong scope')
    expect(result).to eq(success: false, reason: :scope_mismatch)
    expect(allowed?(capability: :mesh, id: alternate)).to be(true)
  end

  it 'refuses to grant work after a disconnect, a denied write or invalid storage' do
    expect(stop(level: 1)).to include(success: true)
    db.run('PRAGMA query_only = ON')
    expect(resume).to include(success: false, reason: :storage_unavailable)
    expect(allowed?(capability: :mesh)).to be(false)
    db.run('PRAGMA query_only = OFF')
    Legion::Data::Model::Local::Extinction::Transition.on(database: db).update(current_level: 'not-a-number')
    expect(allowed?(capability: :read)).to be(false)
    expect(resume).to include(success: false, reason: :storage_unavailable)
    expect(allowed?(capability: :reason, id: alternate)).to be(true)

    allow(local).to receive(:connected?).and_return(false)
    expect(described_class.prepare!).to be(false)
    expect(allowed?(capability: :learn, id: alternate)).to be(false)
    expect(stop(level: 2)).to include(success: false, reason: :storage_unavailable)
  end

  it 'cannot mistake disabled migrations or a lost table for level zero' do
    fresh = Sequel.sqlite
    allow(local).to receive(:connection).and_return(fresh)
    allow(local).to receive(:register_migrations)
    expect(described_class.prepare!).to be(false)
    expect(allowed?(capability: :reason)).to be(false)
    expect(stop(level: 1)).to include(success: false, reason: :storage_unavailable)
    expect(fresh.tables).to eq([])
  ensure
    fresh&.disconnect
  end

  it 'rejects a live database with both table names and an incomplete archive schema' do
    db.rename_column(:extinction_archives, :snapshot, :unexpected_column)
    expect(described_class.prepare!).to be(false)
  end

  it 'includes persisted Defense decisions and rejects contradictory or malformed rows' do
    db.create_table(:extinction_state) do
      primary_key :id
      Integer :current_level
      TrueClass :active
    end
    require 'legion/extensions/agentic/defense/extinction/local_models/state'
    rows = Legion::Data::Model::Local::Extinction::State.on(database: db)
    rows.insert(id: 1, current_level: 2, active: true)
    expect(allowed?(capability: :learn)).to be(false)
    expect(allowed?(capability: :read)).to be(true)
    expect(allowed?(capability: :pursue, id: alternate)).to be(false)
    rows.update(current_level: 4)
    expect(allowed?(capability: :read)).to be(false)
    rows.update(current_level: 0)
    expect(allowed?(capability: :read)).to be(false)
    rows.update(active: 'corrupt')
    expect(allowed?(capability: :read)).to be(false)
    rows.update(active: false)
    expect(allowed?(capability: :learn)).to be(true)
    expect(stop(level: 2)).to include(success: true)
    expect(allowed?(capability: :learn)).to be(false)
    expect(allowed?(capability: :learn, id: alternate)).to be(true)
  end

  it 'retains the latest authorized decision after history compaction', extinction_settings: { max_history: 1 } do
    expect(stop(level: 1)).to include(success: true)
    expect(stop(level: 2)).to include(success: true)
    expect(allowed?(capability: :learn)).to be(false)
    expect(client.extinction_status[:state]).to include(history_count: 1, current_level: 2)
    expect(resume).to include(success: true)
    expect(allowed?(capability: :learn)).to be(true)
  end

  it 'retains containment after closing and reopening the same SQLite file' do
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'policy.db')
      first = Sequel.sqlite(path)
      allow(local).to receive(:connection).and_return(first)
      expect(described_class.prepare!).to be(true)
      expect(stop(level: 2)).to include(success: true)
      persisted = revision
      first.disconnect
      second = Sequel.sqlite(path)
      allow(local).to receive(:connection).and_return(second)
      expect(described_class.prepare!).to be(true)
      expect(allowed?(capability: :reason)).to be(false)
      expect(allowed?(capability: :pursue, id: alternate)).to be(true)
      expect(described_class.status(agent_id: agent)).to include(level: 2)
      expect(revision).to eq(persisted)
    ensure
      second&.disconnect
      first&.disconnect
    end
  end

  it 'serializes competing writers so a duplicate does not count twice' do
    outcomes = Array.new(4) do
      Thread.new { stop(level: 2, target: Legion::Extensions::Extinction::Client.new(agent_id: agent)) }
    end.map(&:value)
    expect(outcomes.count { |outcome| outcome[:success] }).to eq(1)
    expect(outcomes.count { |outcome| outcome[:reason] == :invalid_escalation }).to eq(3)
    expect(client.extinction_status[:state]).to include(history_count: 1, current_level: 2)
  end
end
