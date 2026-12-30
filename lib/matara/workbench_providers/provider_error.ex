defmodule Matara.WorkbenchProviders.ProviderError do
  @moduledoc "The JSON-RPC error a Workbench Provider answered a call with."

  @enforce_keys [:reason, :code, :message]
  defstruct [:reason, :code, :message, :data]
end
