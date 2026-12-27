defmodule Matara.WorkbenchProviders.FileRead do
  @moduledoc "A file of a Workbench for a Workbench Provider to send to an address."

  @derive {Inspect, except: [:to]}
  @enforce_keys [:path, :to, :timeout_ms]
  defstruct @enforce_keys
end
