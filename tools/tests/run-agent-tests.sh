#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/richer-agent.XXXXXX")
trap 'rm -rf "$test_dir"' EXIT HUP INT TERM
set --
if [ "$(uname -s)" = Linux ]; then set -- -use-ld=lld; fi
swiftc "$@" -O -module-cache-path "$test_dir/modules" Richer/Core/LLM/LLMClient.swift \
  Richer/Features/Agent/AgentSession.swift tools/tests/AgentTests.swift -o "$test_dir/agent-tests"
"$test_dir/agent-tests"
