# lex-extinction

Five-level safety containment and termination protocol for LegionIO agents. The final level records an irreversible installation stop and reports the outcome of the optional erasure request separately.

## Containment Levels

| Level | Name | Authority Required | Reversible |
|-------|------|--------------------|------------|
| 0 | Normal | none | yes |
| 1 | Mesh isolation | governance council | yes |
| 2 | Capability suspension | governance council | yes |
| 3 | Memory lockdown | council + executive | yes |
| 4 | Installation stop and erasure request | physical keyholders | **no** |

## Installation

```ruby
gem 'lex-extinction'
```

Use Ruby 3.4 or later with `legion-data` 1.11.12 or later and
`legion-settings` 1.4.5 or later. The local gate uses SQLite's
[`table_list` catalog](https://www.sqlite.org/pragma.html#pragma_table_list)
from SQLite 3.37 or later. Install `lex-agentic-defense` 0.1.13 or
later if this installation uses Defense or its database contains Defense state.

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

# Archive the installation. Before a standalone client connects, this is a simulation.
client.archive_agent(agent_id: nil, reason: 'Post-incident review')
```

The examples assume a connected, prepared Data Local database. Before connection,
an unhosted installation client reports `simulated: true` and emits no effects.
`client.reset!` clears that client's simulation without changing durable history.
`client.options` holds constructor arguments. The native `client.settings` helper
reads only `extensions.extinction`.

## GAIA containment

Use the read-only entry point to check the active policy without starting workers,
loading runners or invoking erasure.
Call `prepare!` after Data Local connects and before starting private work. It registers
the local migrations and verifies the columns of both protocol models. Ordinary
permission checks only read SQLite. With automatic migrations disabled, the
installation must already have both schemas.

```ruby
require 'legion/extensions/extinction/containment'

ready = Legion::Extensions::Extinction::Containment.prepare!
allowed = ready && Legion::Extensions::Extinction::Containment.allowed?(agent_id: configured_agent_id, capability: :pursue)
can_prepare = ready && Legion::Extensions::Extinction::Containment.allowed_all?(
  agent_id: configured_agent_id, capabilities: %i[read learn pursue]
)
status = Legion::Extensions::Extinction::Containment.status(agent_id: configured_agent_id)
```

Use a stable, trusted installation or agent ID. The effective level is the highest of
the named agent's state, the installation-wide state, and the existing
`lex-agentic-defense` singleton in the same SQLite database. An invalid scope,
unrecognized capability, inconsistent state or unavailable database denies the check.
The Defense model requires its table at load time. The gate checks SQLite schema
metadata first because persisted decisions can outlive the process that registered
the migrations. It looks up only the state and migration marker names.
A missing Defense model, a missing table after a Defense migration, or a view
or temporary table using either name denies the check.

| Default starting level | Additional capabilities withheld from GAIA |
|---|---|
| 1 | `:mesh`, `:reason` for model calls and `:pursue` for autonomous work |
| 2 | `:learn` for private learning and updates |
| 3 | `:read` for private memory access |
| 4 | All of the above remain withheld |

For one decision that requires several capabilities, pass a nonempty array of
distinct capability symbols to `allowed_all?`. It reads the effective policy once,
checks every requested capability against the same thresholds and revision,
and logs each decision. It returns true only if all pass. Each new call reads
the policy again. Empty lists, duplicate entries and unknown names are denied.

Check before dispatch and again before accepting an in-flight result. The gate returns
a decision for the instant of the read. The caller enforces it. A decision never
authorizes sending, deleting, or taking external actions.

Keep `status[:revision]` from before dispatch. Pass it as `revision:` on the second
`allowed?` or `allowed_all?` check. A pause followed by a release invalidates that work even when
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

Invalid agent identifiers return `success: false, reason: :invalid_agent`. Requests
that retarget a bound client return `:scope_mismatch`. A named archive uses the
agent's effective level and requires Data Local, including when the caller supplies
the agent ID to an unbound client. With storage offline it returns
`:storage_unavailable`. Only an unhosted installation simulation can archive
offline by explicitly passing `agent_id: nil`. Its result includes `simulated: true`.

## Runner Methods

| Method | Key Args | Returns |
|--------|----------|---------|
| `escalate` | `level:, authority:, reason:` | `{ success:, previous_level:, current_level: }` |
| `deescalate` | `target_level:, authority:, reason:` | `{ success:, previous_level:, current_level: }` |
| `extinction_status` | — | `{ success:, state:, level_info: }` |
| `monitor_protocol` | — | `{ success:, state:, stale:, checked_at: }` |
| `archive_agent` | `agent_id:, reason:, metadata: {}` | `{ success:, archive: }` |
| `full_termination` | `agent_id:, authority:, reason:` | governance check → archive → escalate(4) |

If the latest transition has an invalid timestamp, `monitor_protocol` returns
`{ success: false, reason: :invalid_timestamp }`. The monitor checks the record again
on the next tick. The containment decision remains in effect.

### Level 4 and erasure

Level 4 is an irreversible installation-wide stop. The `agent_id` on
`full_termination` selects the archive subject. A client bound to one agent
cannot request this operation. A successful durable level 4 `escalate` reports
the recorded level and the optional Privatecore client's erasure outcome.

`full_termination` checks physical-keyholder authority before creating an archive.
With Social governance installed and `governance_required` enabled, it requests
`:human_deliberation`. A denial returns `:governance_blocked` with the review
reason. The optional governance check cannot substitute for host authentication.

| `erasure` | Meaning |
|---|---|
| `:unavailable` | The host has no compatible public Privatecore client. |
| `:unconfirmed` | The provider returned missing, incomplete, conflicting or incorrectly scoped evidence. |
| `:confirmed` | The provider supplied an explicit receipt for completed, durable installation erasure. |

The optional client's existing `full_erasure` operation must return a symbol-keyed
hash containing exactly `success: true`, `status: :completed`, `durable: true`,
`erased: true`, `scope: :installation`, `agent_id: 'self'` and `receipt_id`.
The opaque ID must be 16–128 ASCII letters, digits, hyphens or underscores and
start with a letter or digit. Extinction checks the receipt locally and keeps
its ID out of the response and audit. The provider owns the deletion evidence.
An empty array, a cleared trace count or a generic success supplies no such
evidence. Privatecore 0.2.2 has no public installation eraser and therefore
reports `:unavailable`.

Without confirmation, `full_termination` returns `success: false`,
`reason: :erasure_unconfirmed`, the erasure outcome and `current_level: 4`.
If the client raises, the runner passes the original exception and stack to
`handle_exception` and re-raises it. The committed level remains irreversible.
Repeating the same escalation cannot retry erasure. An explicitly unscoped
offline simulation never calls Privatecore. An ignored archive write, a disconnect
or a change of database between the archive and escalation stops termination
before the transition and reports `:storage_unavailable`.

## Diagnostics

Debug logs show the checked agent, capability, level, threshold, revision,
decision and reason. A stale revision means containment changed after work
began. The monitor reports the last transition and configured threshold when
the state is stale. Info logs distinguish simulated and durable transitions
and record the measured duration of the transition in milliseconds.
Client resets report whether the client had cached protocol state. They leave
the durable level intact. A scope mismatch identifies the attempted operation.

## Configuration

Move any previous top-level `extinction` settings under `extensions.extinction`.

```yaml
extensions:
  extinction:
    governance_required: true       # check Social governance when installed
    archive_on_escalate: true       # automatically archive a successful escalation
    archive_from_level: 3           # first escalation level to archive
    stale_threshold_hours: 24       # hours before monitor reports stale protocol state
    monitor_interval: 300           # seconds between background monitor ticks
    max_history: 500                # transition records retained per scope
    blocked_at:
      mesh: 1
      reason: 1
      pursue: 1
      learn: 2
      read: 3
```

Each `blocked_at` setting is the first level that denies that capability. To
withhold private reads at isolation, set only `blocked_at.read` to `1`.
Omitted capabilities keep the defaults above. Use integer levels from `0`
(always denied) through the listed default. Unknown capabilities, noninteger
values and later thresholds invalidate the entire map and deny all capability
checks. Changing these settings leaves the recorded level, authority rules
and transition history intact.

Use booleans for `governance_required` and `archive_on_escalate`. With automatic archiving enabled, set
`archive_from_level` to `1`, `2` or `3` to include that level and every higher
level. The separate archive before full termination still runs. A malformed
archive policy rejects escalation before any change. An invalid governance
switch rejects termination.

`max_history` accepts integers from 1 through 500. A successful transition
trims only its scope's history. It preserves the latest decision and previously
saved archives. Invalid limits prevent the transition. Both monitor durations
accept positive, finite numbers, including fractions. The actor reads
`monitor_interval` when it starts. The runner reads `stale_threshold_hours` on
each check.

## Actors

| Actor | Interval | What It Does |
|-------|----------|--------------|
| `ProtocolMonitor` | Every 300s | Checks protocol state and reports whether it is stale |

## Architecture Notes

- Data Local stores bounded transition histories and archives using opaque scope keys. Only an unscoped standalone client can simulate a protocol before Data Local connects. Simulated transitions report `simulated: true`, emit no effects and never supply a GAIA permission decision.
- Installation-wide escalations emit `extinction.escalated` and `extinction.level_N`. Releases emit `extinction.deescalated` when the event bus is present. Both scopes submit `lifecycle_transition` events to the host audit service when available.
- The host discovers `ProtocolMonitor` as a local `Every` actor. It runs `monitor_protocol` without generating a task or checking downstream relationships.
- Code that calls `Legion::Extensions::Extinction::Helpers::Levels` directly passes the level by keyword, for example `Legion::Extensions::Extinction::Helpers::Levels.reversible?(level: 2)`.

## Development

```bash
bundle install
mkdir -p tmp
bundle exec rspec --format json --out tmp/rspec_results.json --format progress --out tmp/rspec_progress.txt
bundle exec rubocop -A
```

## License

MIT
