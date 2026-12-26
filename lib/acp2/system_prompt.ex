defmodule ACP2.SystemPrompt do
  @moduledoc false
  @enforce_keys [:content]
  defstruct [:content, mode: "append"]
end
