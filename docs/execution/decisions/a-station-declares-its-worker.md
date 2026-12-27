# A Station declares its Worker

A Station states how its work is done under `worker`:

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

`worker` is optional. Without it the Station gets the Ducktory Harness and no *Workbench* requirements; `workbench` is optional too. `llm` is the one key of `worker`, and `harness` has exactly one key, the *Harness*'s name, whose value is that *Harness*'s settings. These are one-ofs written as a key, as Kubernetes does for volume kinds, so a typed language reads each variant straight into its own type. Matara stores the settings as written and doesn't check them; a wrong one fails when the agent starts. `inference` in them names the *Extension* that gives the agent its model. Every other name is one of the agent's own settings, which Matara sets before the first prompt, `model` first. A Station that names no model gets the *Harness*'s own default. `requires` holds labels, and an offer fits when it carries every one of them with the same value. A Station has one way to run. A *Harness*'s name is lowercase letters, digits and `-`, starts with a letter and has at most 64 characters.
