# Richer development guidelines

## Agent and plugin boundaries

- Keep the agent core focused on the loop, scheduling, context, tool discovery and dispatch, cancellation, budgets, approval enforcement and evidence handling.
- Let the agent choose tools from their capabilities. Keep tool names, service-specific prompts, target resolution, schemas, execution and compatibility rules in plugins or adapters. Avoid routing by brand, example query or plugin name in the core.
- Require host verification for reusable permissions. Preserve manual approval, cancellation and denial across all execution paths. Test both successful and refused operations.
- When modifying legacy integrations, move special cases to the owning adapter and preserve existing contracts with regression tests.

## Efficiency

- Consider model round trips and token use alongside latency, CPU, memory, wakeups and battery impact. Compare relevant Codex and Claude Code patterns when designing agent changes.
- Prefer compact catalogs, lazy discovery, bounded results and event-driven work. Release resources after use. Avoid unnecessary prompts, background indexing, timers and resident helpers.
- Test the common path as well as failure and fallback paths. Distinguish measured token counts from payload sizes, live runs from simulations and power measurements from CPU or wakeup proxies.
