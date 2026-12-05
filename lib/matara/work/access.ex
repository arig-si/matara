defmodule Matara.Work.Access do
  @moduledoc false
  alias Matara.Access.Scope
  alias Matara.Work.Queries

  def runner_command_allowed(scope, item \\ nil)

  def runner_command_allowed(%Scope{kind: :runner, subject_id: id}, %{id: id, state: "paused"}) do
    {:error,
     {:rule,
      "Work Item #{id} is paused because its budget ran out. Its customer must raise its budget above its current spend before you can make changes."}}
  end

  def runner_command_allowed(%Scope{kind: :runner, subject_id: id}, %{id: id}), do: :ok

  def runner_command_allowed(%Scope{kind: :runner, subject_id: id} = scope, _target) do
    with {:ok, own_item} <- Queries.Items.fetch_visible_item(scope, id),
         do: runner_command_allowed(scope, own_item)
  end

  def runner_command_allowed(_scope, _item), do: :ok
end
