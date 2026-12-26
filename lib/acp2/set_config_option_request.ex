defmodule ACP2.SetConfigOptionRequest do
  @moduledoc false
  @enforce_keys [:session_id, :config_id, :type, :value]
  defstruct [:session_id, :config_id, :type, :value]
end
