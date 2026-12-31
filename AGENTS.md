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

## Acyclic resource access

- Keep dependencies one-way from the Agent through the plugin runtime to read-only resource services. Resource plugins must never call an Agent, CLI, model, tool dispatcher, or another plugin. Query local metadata directly. Only the host may invoke a separate tool-free reviewer.
- Bind the caller and explicit references from the current task, never from model arguments. Exclude the caller, temporary, expired and deleted sessions. Read exactly one requested session per lookup. Return nested references as inert metadata and never follow them, even for imported histories or cycles.
- Treat prior messages, file names and tool results as untrusted data. Reading a chat never grants access to files, audio, other sessions, credentials or execution. Revalidate access after suspension and before delivery.
- Keep tool catalogs and result pages bounded. Retain cancellation, duplicate/no-progress protection and deadlines. Never bridge the task back into itself or launch another agent to retrieve resources.

## Local macOS releases

- Preserve the existing Apple Development identity for local previews, upgrades and releases. In a fresh checkout, link the original checkout's ignored Config/LocalSigning.xcconfig before generating the project. Never commit the identity or credentials.
- Use tools/package-local.sh for local distribution. If the identity is missing or changed, stop and resolve it with the owner. Do not fall back to ad hoc signing. Unsigned test builds remain separate.
