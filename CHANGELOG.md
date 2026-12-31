# Changelog

## [0.2.16] - 2026-12-31

### Fixed
- Compile SQLite from source on Ruby 4.1 previews so the full test suite loads an extension built for the preview ABI. Stable Ruby versions retain their normal dependency selection.

## [0.2.15] - 2026-12-22

### Added
- Check multiple required capabilities together with `Containment.allowed_all?`. Each call reads one fresh local policy, applies a consistent set of thresholds and logs every capability decision. Single checks keep the existing `allowed?` interface.

### Changed
- Identify the rejected operation on client scope mismatches and distinguish clearing a client’s cached protocol state from a durable level change.
- Log capability decisions, revisions, protocol checks, transition timing and denied requests through Legion Logging. Preserve the original exception and stack when reporting storage, event, governance, audit and erasure failures.

### Fixed
- Require a complete, durable installation receipt from the existing Privatecore operation before reporting confirmed erasure. A boolean, a generic success, an array count or contradictory evidence leaves erasure unconfirmed and the irreversible stop intact.

## [0.2.14] - 2026-12-18

### Dependencies
- Require `legion-logging` 1.5.0 or later for native exception reporting in standalone and hosted use.
- Require `legion-data` 1.11.12 for connection-scoped local models and `legion-settings` 1.4.5 for registered defaults. Install `lex-agentic-defense` 0.1.13 or later when the local database contains Defense state.

### Changed
- Read extension settings from the native helper after registering defaults once. Use `client.options` for constructor arguments and `client.reset!` for standalone simulation cleanup. The runner exposes only the six protocol operations.
- Pass `level:` to the level lookup helpers. The existing runner operation keywords are unchanged.

### Added
- Give GAIA a read-only capability check for learning, provider calls, goal work, mesh traffic and private memory access. Honor both installation-wide stops and the existing Defense protocol.
- Support agent-scoped reversible transitions and persist them in Data Local across restarts. Isolate their notifications from installation-wide side effects.
- Invalidate model results across a pause and release, even after bounded history compaction.
- Let operators withhold GAIA capabilities earlier through `extensions.extinction.blocked_at` and start automatic archives earlier with `archive_from_level`. Existing protection levels remain the latest allowed thresholds.

### Fixed
- Use named local models for transitions, archives and the Defense singleton. Deny access if an existing Defense schema loses its table or model.
- Check only the two Defense names through a connection-scoped SQLite catalog model. Honor mixed-case identifiers and deny ambiguous views, shadowed tables or a missing state table.
- Verify the live columns of both protocol models during preparation. Register migrations on the first write without probing application tables on every write.
- Keep installation archives separate from an agent called `self`. Reject an ignored archive write or a switch to another live database before level 4.
- Send keyword event payloads and lifecycle audit records through the host. Check physical-keyholder authority and request human deliberation from the optional Social governance client before archiving a termination.
- Reject invalid agent IDs before storage access or governance checks. Require durable storage for named archives and preserve explicitly unscoped standalone simulations.
- Report malformed transition timestamps without exposing the stored value or disrupting later monitor checks.
- Distinguish irreversible level 4 containment from confirmed Privatecore erasure. Report unavailable or unconfirmed erasure, sanitize failure logs and propagate the original exception.
- Schedule `ProtocolMonitor` through the standard `Every` runner selector so each tick checks protocol state without the legacy dispatch warning.
- Use the SQLite connection and registered migrations for protocol records and archives. Earlier calls to missing key-value methods could lose containment across restarts.
- Check the latest durable level inside each transition transaction. Reject invalid state and withhold private capabilities when storage is unavailable.
- Load extension defaults from `extensions.extinction` and report operational failures without including private request or database text. Move any prior top-level settings to this namespace.
- Read the same extension settings from standalone clients and the host monitor. Propagate programming errors from host notifications.
- Mark offline simulations explicitly and withhold their side effects. A loaded host cannot fall back to simulation after a database failure.
- Validate capability thresholds, archive and governance switches, transition history limits and monitor durations before using them. Preserve the stored decisions and archives when the policy changes.

## [0.2.13] - 2026-08-03
### Changed
- **Exception visibility (never swallow):** 1 exception-swallowing `log.debug` in `protocol_monitor` interval-setting lookup raised to `warn`.

## [0.2.12] - 2026-06-01
### Fixed
- Archiver no longer hardcodes `current_protocol_level` to 0; runner passes actual protocol state level
- Client options (`@opts`) now merge into every runner call instead of being silently ignored
- Added `reset!` for test isolation; clarified `extend self` + `include` per-instance state behavior
- README `archive_on_escalate` default aligned with actual code default (`true`)

## [0.2.11] - 2026-04-22
### Fixed
- ProtocolMonitor actor now delegates to runner instead of reimplementing a stub that always returned level 0
- Governance gate in `full_termination` calls `validate_action` (exists) instead of `review_transition` (did not exist); rescue now returns `success: false` instead of silently passing
- Escalation effects emit `Legion::Events` at each level for other extensions to react
- Cryptographic erasure `rescue nil` replaced with `rescue StandardError => e` + `log.error`

## [0.2.10] - 2026-04-15
### Changed
- Set `mcp_tools?`, `mcp_tools_deferred?`, and `transport_required?` to `false` — internal cognitive pipeline extension

## [0.2.9] - 2026-03-30

### Changed
- update to rubocop-legion 0.1.7, resolve all offenses

## [0.2.8] - 2026-03-27

### Fixed
- Capture exception in `ProtocolMonitor#time` rescue block (`rescue StandardError => e`) and log debug message to satisfy CI Rescue Logging lint

## [0.2.7] - 2026-03-27

### Fixed
- Replace `log&.method` safe-navigation calls with `log.method` so CI "Rescue Logging" regex (`\blog\.`) matches all log calls in rescue blocks

## [0.2.6] - 2026-03-27

### Fixed
- Replace direct `Legion::Logging.*` calls with `log&.*` (per-extension tagged logger) in all lib files to pass Helper Migration CI lint

## [0.2.5] - 2026-03-27

### Fixed
- ProtocolMonitor actor: `module Actors` → `module Actor` to match framework convention

## [0.2.4] - 2026-03-27

### Fixed
- `data_required?` and `remote_invocable?` defined as proper `def self.` methods instead of calling the method with an argument

## [0.2.3] - 2026-03-26

### Changed
- fix remote_invocable? and data_required? to use class methods for local dispatch

## [0.2.2] - 2026-03-22

### Changed
- Add legion-logging, legion-settings, legion-json, legion-cache, legion-crypt, legion-data, and legion-transport as runtime dependencies
- Update spec_helper with real sub-gem helper stubs replacing hand-rolled Legion::Logging stub

## [0.2.0] - 2026-03-22

### Added
- Initial release of lex-extinction: five-level agent lifecycle termination protocol
- `Helpers::Levels` with frozen LEVELS constant, authority and reversibility lookups
- `Helpers::ProtocolState` state machine with escalate/deescalate, history (capped at 500), and optional local persistence
- `Helpers::Archiver` for capturing agent state before termination, with optional Legion::Data::Local persistence
- `Runners::Extinction` module with escalate, deescalate, extinction_status, monitor_protocol, archive_agent, and full_termination
- `Actors::ProtocolMonitor` self-contained Every actor (300s interval, guarded by defined?(Legion::Extensions::Actors::Every))
- `Client` standalone class including all runner methods
- `Settings` module with DEFAULTS hash and settings accessor with Legion::Settings fallback
- Governance gate on full_termination (delegates to Legion::Extensions::Governance when loaded)
- Audit trail via Legion::Extensions::Audit when loaded
- Event emission via Legion::Events when loaded
- Side effects per escalation level: mesh isolation (1), capability suspension (2), memory lockdown (3), cryptographic erasure (4)
- Full guard pattern for all optional dependencies
- 47 RSpec examples, 0 failures
