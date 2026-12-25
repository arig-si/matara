defmodule Matara.WorkbenchProviders.FileWrite do
  @moduledoc "A file for a Workbench Provider to fetch from an address and write in a Workbench."

  @derive {Inspect, except: [:from]}
  @enforce_keys [:path, :from, :timeout_ms]
  defstruct @enforce_keys
end
