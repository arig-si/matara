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

  def person_writer(scope) do
    if Scope.member?(scope), do: :ok, else: {:error, :forbidden}
  end

  def supplier(%Scope{kind: :runner, subject_id: id, station_id: station_id}, %{
        id: id,
        station_id: station_id
      }),
      do: :ok

  def supplier(_, _), do: {:error, :forbidden}

  def runtime(%Scope{kind: :runtime}), do: :ok
  def runtime(_), do: {:error, :forbidden}

  def extension_runner(%Scope{kind: kind}) when kind in [:runner, :system], do: :ok
  def extension_runner(_), do: {:error, :forbidden}

  def action_customer(
        %Scope{kind: :runner, subject_id: parent_id, station_id: station_id},
        %{parent_id: parent_id, customer_station_id: station_id}
      ),
      do: :ok

  def action_customer(scope, %{parent_id: nil}), do: person_writer(scope)

  def action_customer(_scope, _item), do: {:error, :forbidden}

  def retry(%Scope{kind: :person, role: :owner}, %{held_kind: kind}) when not is_nil(kind),
    do: :ok

  def retry(scope, item), do: action_customer(scope, item)
end
