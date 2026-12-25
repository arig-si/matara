defmodule Matara.WorkbenchProviders.Inference do
  @moduledoc "Where one agent finds its model, when an Extension provides it."

  @derive {Inspect, except: [:key]}
  @enforce_keys [:path, :api, :key, :model]
  defstruct @enforce_keys
end
