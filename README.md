# lex-extinction

Five-level safety containment and termination protocol for LegionIO agents. Provides escalating isolation, suspension, lockdown, and irreversible cryptographic erasure, with authority-gated transitions at each level.

## Containment Levels

| Level | Name | Authority Required | Reversible |
|-------|------|--------------------|------------|
| 0 | Normal | none | yes |
| 1 | Mesh isolation | governance council | yes |
| 2 | Capability suspension | governance council | yes |
| 3 | Memory lockdown | council + executive | yes |
| 4 | Cryptographic erasure | physical keyholders | **no** |

## Installation

```ruby
gem 'lex-extinction'
```

## Usage

```ruby
require 'legion/extensions/extinction'
require 'legion/extensions/extinction/client'

client = Legion::Extensions::Extinction::Client.new

# Check current protocol state
client.extinction_status
# => { success: true, state: { current_level: 0, level_name: :normal, ... }, level_info: { ... } }

# Escalate to mesh isolation
client.escalate(level: 1, authority: :governance_council, reason: 'Anomalous behavior detected')
# => { success: true, previous_level: 0, current_level: 1 }

# De-escalate when resolved
client.deescalate(target_level: 0, authority: :governance_council, reason: 'Issue resolved')
# => { success: true, previous_level: 1, current_level: 0 }

# Full termination (governance check + archive + escalate to level 4)
client.full_termination(
  agent_id: 'agent-42',
  authority: :physical_keyholders,
  reason: 'Unrecoverable safety violation'
)
```

## GAIA containment

Use the read-only entry point to check the active policy. It loads no worker, runner, eraser or model.
Call `prepare!` after Data Local connects and before starting private work. This registers
the local migrations. Ordinary permission checks only read SQLite.

```ruby
require 'legion/extensions/extinction/containment'

ready = Legion::Extensions::Extinction::Containment.prepare!
allowed = ready && Legion::Extensions::Extinction::Containment.allowed?(agent_id: configured_agent_id, capability: :pursue)
status = Legion::Extensions::Extinction::Containment.status(agent_id: configured_agent_id)
```

Use a stable, trusted installation or agent ID. The effective level is the highest of
the named agent's state, the installation-wide state, and the existing
`lex-agentic-defense` singleton in the same SQLite database. An invalid scope,
unrecognized capability, inconsistent state or unavailable database denies the check.

| Starting level | Additional capabilities withheld from GAIA |
|---|---|
| 1 | `:mesh`, `:reason` for model calls and `:pursue` for autonomous work |
| 2 | `:learn` for private learning and updates |
| 3 | `:read` for private memory access |
| 4 | All of the above remain withheld |

Check before dispatch and again before accepting an in-flight result. The gate returns
a decision for the instant of the read. The caller enforces it. A decision never
authorizes sending, deleting, or taking external actions.

Keep `status[:revision]` from before dispatch. Pass it as `revision:` on the second
`allowed?` check. A pause followed by a release invalidates that work even when
the current level has returned to normal. Unrelated agents' transitions leave this
token unchanged. Older Defense databases use their prior history fingerprint until
their durable transition counter migration runs.

The authorized runner accepts `agent_id:` for reversible levels 1–3.
`Legion::Extensions::Extinction::Client.new(agent_id: configured_agent_id)` supplies that scope on calls.
Scoped transitions require Data Local and emit `extinction.agent.escalated` or
`extinction.agent.deescalated`. They cannot lift an installation-wide stop, trigger
installation-wide effects or initiate level 4. The legacy termination entry point
remains installation-wide. Use `extinction_status` for the selected protocol's history
and `Legion::Extensions::Extinction::Containment.status` for the effective level. Every transition still requires
the authority for the stricter level. The host must authenticate that authority.

## Runner Methods

| Method | Key Args | Returns |
|--------|----------|---------|
| `escalate` | `level:, authority:, reason:` | `{ success:, previous_level:, current_level: }` |
| `deescalate` | `target_level:, authority:, reason:` | `{ success:, previous_level:, current_level: }` |
| `extinction_status` | — | `{ success:, state:, level_info: }` |
| `monitor_protocol` | — | `{ success:, state:, stale:, checked_at: }` |
| `archive_agent` | `agent_id:, reason:, metadata: {}` | `{ success:, archive: }` |
| `full_termination` | `agent_id:, authority:, reason:` | governance check → archive → escalate(4) |

## Configuration

Move any previous top-level `extinction` settings under `extensions.extinction`.

```yaml
extensions:
  extinction:
    governance_required: true       # check lex-governance before full_termination
    archive_on_escalate: true       # auto-archive at level >= 3
    stale_threshold_hours: 24       # hours before monitor reports stale protocol state
    monitor_interval: 300           # seconds between background monitor ticks
    max_history: 500                # transition records retained per scope
```

## Actors

| Actor | Interval | What It Does |
|-------|----------|--------------|
| `ProtocolMonitor` | Every 300s | Checks protocol state and reports whether it is stale |

## Architecture Notes

- The legacy level 4 runner may call the optional `lex-privatecore` client. A containment decision provides no evidence that stored copies were erased.
- Data Local stores bounded transition histories and archives using opaque scope keys. Only an unscoped standalone client can simulate a protocol before Data Local connects. Simulated transitions report `simulated: true`, emit no effects and never supply a GAIA permission decision.
- Installation-wide escalations and de-escalations emit `extinction.escalated`, `extinction.deescalated` and `extinction.level_N` notifications when the event bus is present. Both scopes report to the audit extension when available.
- `lex-governance` integration is guarded with `defined?()` — the gem functions without it.

## Development

```bash
bundle install
bundle exec rspec
bundle exec rubocop
```

## License

MIT
