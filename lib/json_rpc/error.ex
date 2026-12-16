defmodule JSONRPC.Error do
  @moduledoc false
  @enforce_keys [:id, :code, :message]
  defstruct [:id, :code, :message, :data]

  def new(id, :parse_error), do: %__MODULE__{id: id, code: -32_700, message: "Parse error"}

  def new(id, :invalid_request),
    do: %__MODULE__{id: id, code: -32_600, message: "Invalid Request"}

  def new(id, :method_not_found),
    do: %__MODULE__{id: id, code: -32_601, message: "Method not found"}

  def new(id, :invalid_params), do: %__MODULE__{id: id, code: -32_602, message: "Invalid params"}
  def new(id, :internal_error), do: %__MODULE__{id: id, code: -32_603, message: "Internal error"}
end
