defmodule Matara.Runtime.RunnerPrincipal do
  @moduledoc false
  alias Matara.Access.Principal
  alias Matara.Work.Ids

  defstruct [:item_id, :run_id]

  def to_principal(%__MODULE__{item_id: item_id, run_id: run_id}),
    do: %Principal{kind: "runner", id: "#{item_id}/#{run_id}"}

  def from_principal(%Principal{kind: "runner", id: id}) do
    case String.split(id, "/", parts: 2) do
      [item_id] ->
        with {:ok, item_id} <- parse_item_id(item_id),
             do: {:ok, %__MODULE__{item_id: item_id, run_id: nil}}

      [item_id, run_id] ->
        with {:ok, item_id} <- parse_item_id(item_id),
             {:ok, run_id} <- parse_run_id(run_id),
             do: {:ok, %__MODULE__{item_id: item_id, run_id: run_id}}
    end
  end

  def from_principal(%Principal{}), do: {:error, :not_runner_principal}

  defp parse_item_id(item_id) do
    case Ids.parse_work_item_id(item_id) do
      {:ok, item_id} -> {:ok, item_id}
      :error -> {:error, :invalid_work_item_id}
    end
  end

  defp parse_run_id(run_id) do
    case Integer.parse(run_id) do
      {run_id, ""} -> {:ok, run_id}
      _ -> {:error, :invalid_run_id}
    end
  end
end
