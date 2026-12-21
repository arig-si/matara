defmodule Matara.WorkbenchProviders.ProviderError do
  @moduledoc "The JSON-RPC error a Workbench Provider answered a call with."

  @enforce_keys [:code, :message]
  defstruct [:code, :message, :data]
end
