defmodule Matara.WorkbenchProviders.CommandResult do
  @moduledoc "What a command a Workbench Provider ran in a Workbench ended with."

  @derive {Inspect, except: [:stdout, :stderr]}
  @enforce_keys [:exit_code, :stdout, :stderr, :truncated]
  defstruct @enforce_keys
end
