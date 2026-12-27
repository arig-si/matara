defmodule ACP2.PromptRequest do
  @moduledoc false
  @enforce_keys [:session_id, :prompt]
  defstruct [:session_id, :prompt]
end
