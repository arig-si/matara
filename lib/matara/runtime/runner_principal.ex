defmodule Matara.Runtime.RunnerPrincipal do
  @moduledoc false
  alias Matara.Access.Principal

  defstruct [:item_id]

  def to_principal(%__MODULE__{item_id: item_id}),
    do: %Principal{kind: "runner", id: "#{item_id}"}
end
