---
status: accepted
title: A Station declares its Worker
summary: A Station's `worker` key replaces `profiles`; it names one Harness with its settings and optional Workbench requirements, and a Station has one way to run.
---

A Station states how its work is done under `worker`, which replaces `profiles`:

```yaml
stations:
  - name: greeter
    title: Greeter
    worker:
      llm:
        harness:
          claude-code: { model: claude-sonnet-5-5 }
        workbench:
          requires: { gpu: nvidia }
```

`worker` is optional. Without it the Station gets the Ducktory Harness and no *Workbench* requirements; `workbench` is optional too. `llm` is the one key of `worker`, and `harness` has exactly one key, the *Harness*'s name, whose value is that *Harness*'s settings. These are one-ofs written as a key, as Kubernetes does for volume kinds, so a typed language reads each variant straight into its own type. Matara stores the settings as written and doesn't check them; a wrong one fails when the agent starts. A Station that names no model gets the *Harness*'s own default. `requires` holds labels, and an offer fits when it carries every one of them with the same value. A Station has one way to run: choosing between Profiles goes away.
