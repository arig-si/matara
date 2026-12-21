---
status: accepted
title: An agent sees one MCP server, offered inside ACP
summary: Matara offers the `matara` MCP server to an agent as an `acp` server in `session/new`, and a Harness without that capability cannot work with Matara.
---

An agent sees one MCP server, named `matara`, with the tools the Work Item MCP has today, unchanged. Matara offers it inside ACP as a server of type `acp` in `session/new`; the agent's calls come back as `mcp/message`, and Matara answers them as the *Work Item*'s *Worker*. A *Harness* must declare `agentCapabilities.mcpCapabilities.acp`. One that doesn't cannot work with Matara: there is no HTTP fallback, and Matara raises a *Blocker* that says why.

## Consequences

MCP over ACP is still an unstable ACP proposal with the one method `mcp/message`, so it may change under us.
