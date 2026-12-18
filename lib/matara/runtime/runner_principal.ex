defmodule Matara.Runtime.RunnerPrincipal do
  @moduledoc false
  alias Matara.Access.Principal
  alias Matara.Work.Ids

  defstruct [:item_id]

  def to_principal(%__MODULE__{item_id: item_id}),
    do: %Principal{kind: "runner", id: "#{item_id}"}

  def from_principal(%Principal{kind: "runner", id: id}) do
    case Ids.parse_work_item_id(id) do
      {:ok, item_id} -> {:ok, %__MODULE__{item_id: item_id}}
      :error -> {:error, :invalid_work_item_id}
    end
  end

  def from_principal(%Principal{}), do: {:error, :not_runner_principal}
end
