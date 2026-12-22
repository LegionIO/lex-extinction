# lex-extinction

`Legion::Extensions::Extinction` manages agent and installation containment.
The host authenticates the authority behind each transition.

## Five Containment Levels

| Level | Name | Authority Required | Reversible |
|-------|------|--------------------|------------|
| 0 | `:normal` | none | yes |
| 1 | `:mesh_isolation` | `:governance_council` | yes |
| 2 | `:capability_suspension` | `:governance_council` | yes |
| 3 | `:memory_lockdown` | `:council_plus_executive` | yes |
| 4 | `:cryptographic_erasure` | `:physical_keyholders` | **no** |

## Durable state and simulation

- `escalate` moves up the ladder. `deescalate` moves down from a reversible level.
  Both check authority for the stricter level. Agent scopes allow levels 0–3.
  Level 4 and `full_termination` act on the installation.
- Call `Legion::Extensions::Extinction::Containment.prepare!` after Data Local connects.
  Permission checks read the strictest of the agent, installation and optional
  Defense states. Save the revision before dispatch and pass it to `allowed?`
  again before accepting a delayed result.
- Use the named local transition, archive and schema models. Defense owns the
  optional state model. A missing state after migration, an ambiguous schema
  or unavailable storage must deny access.
- A standalone client without an agent ID can simulate before connecting.
  A simulation never grants permission or triggers external effects. Named
  archives need durable storage. `client.options` stays separate from settings.

## Settings and scheduling

The [extension defaults](lib/legion/extensions/extinction/settings.rb) register
under `extensions.extinction`. The host discovers
`Legion::Extensions::Extinction::Actor::ProtocolMonitor` and uses its
`function` selector to run `monitor_protocol`. The interval defaults to
300 seconds. The monitor checks `stale_threshold_hours` on each run.

Keep `max_history` between 1 and 500 per scope. `blocked_at` can withhold
capabilities earlier. `archive_on_escalate` defaults to true and
`archive_from_level` defaults to 3. See the [configuration examples](README.md#configuration).

## Integration points

- With `governance_required` enabled, installed Social governance reviews
  full termination before the archive. An ignored archive write or changed
  database must stop termination.
- The irreversible level and Privatecore's erasure confirmation are distinct
  results. Tests must use an isolated database and stand-ins for erasure.
- Agent events use `extinction.agent.escalated` and `extinction.agent.deescalated`.
  Installation events use `extinction.escalated`, `extinction.deescalated`
  and `extinction.level_N`. The host records lifecycle transitions through
  `Legion::Audit.record`.

See [runner operations](README.md#runner-methods) and [development checks](README.md#development).
