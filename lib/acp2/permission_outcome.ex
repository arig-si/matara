defmodule ACP2.PermissionOutcome do
  @moduledoc false
  @enforce_keys [:outcome]
  defstruct [:outcome, :option_id]
end
