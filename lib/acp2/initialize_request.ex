defmodule ACP2.InitializeRequest do
  @moduledoc false
  @enforce_keys [:info]
  defstruct [:info, protocol_version: 2, capabilities: %{}]
end
