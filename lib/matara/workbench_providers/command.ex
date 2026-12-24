defmodule Matara.WorkbenchProviders.Command do
  @moduledoc "A command for a Workbench Provider to run in a Workbench."

  @derive {Inspect, except: [:stdin, :env]}
  @enforce_keys [:command, :timeout_ms]
  defstruct [:command, :stdin, :timeout_ms, env: %{}]
end
