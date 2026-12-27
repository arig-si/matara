# An agent sees one MCP server, offered inside ACP

An agent sees one MCP server, named `matara`, with the tools the Work Item MCP has today, unchanged. Matara offers it inside ACP version 2 as a server of type `acp` in `session/new`; the agent's calls come back as `mcp/message`, and Matara answers them as the *Work Item*'s *Worker*. A *Harness* must speak version 2 and declare `capabilities.session.mcp.acp`. One that doesn't cannot work with Matara: there is no HTTP fallback, and Matara raises a *Blocker* that says why.

## Consequences

MCP over ACP is still an unstable ACP proposal with the one method `mcp/message`, so it may change under us.
