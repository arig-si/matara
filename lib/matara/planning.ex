defmodule Matara.Planning do
  @moduledoc false

  import Ecto.Changeset, only: [change: 1, optimistic_lock: 2, put_assoc: 3, unique_constraint: 3]
  import Ecto.Query

  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Planning.WorkPlan
  alias Matara.Repo
  alias Matara.Work

  @upsert_states ~w(in_handoff pushed_back in_work)
  @changed "Another call changed your Work Plan at the same time, so nothing of this one was " <>
             "saved. Call upsert_work_plan again."

  def get_work_plan(%Scope{} = scope, work_item),
    do:
      WorkPlan |> readable_by(scope) |> preload(:parts) |> Repo.get_by(work_item_id: work_item.id)

  def get_work_plan!(%Scope{} = scope, work_item),
    do:
      WorkPlan
      |> readable_by(scope)
      |> preload(:parts)
      |> Repo.get_by!(work_item_id: work_item.id)

  def fetch_work_part(%Scope{} = scope, work_item, key) do
    work_plan = get_work_plan(scope, work_item) || new_work_plan(work_item)

    WorkPlan.fetch_work_part(work_plan, key)
  end

  def create_work_plan(%Scope{} = scope, work_item, contributes_to_work_part) do
    with :ok <- authorize_customer(scope, work_item) do
      work_item
      |> new_work_plan()
      |> change()
      |> put_assoc(:contributes_to_work_part, contributes_to_work_part)
      |> Repo.insert(
        on_conflict: {:replace, [:contributes_to_work_part_id, :updated_at]},
        conflict_target: :work_item_id
      )
    end
  end

  def upsert_work_plan(%Scope{} = scope, work_item, attrs) do
    with :ok <- authorize(scope, work_item),
         :ok <- check_state(work_item) do
      work_plan = get_work_plan(scope, work_item) || new_work_plan(work_item)

      work_plan |> WorkPlan.changeset(attrs, DateTime.utc_now(:second)) |> save()
    end
  end

  def check_all_work_parts_ended(scope, work_item) do
    case get_work_plan(scope, work_item) do
      nil -> :ok
      work_plan -> WorkPlan.check_all_work_parts_ended(work_plan)
    end
  end

  defp authorize(scope, work_item) do
    if Work.worker?(work_item, scope),
      do: :ok,
      else:
        {:error,
         {:forbidden, "Only the Worker of Work Item #{work_item.id} can change its Work Plan."}}
  end

  defp authorize_customer(scope, work_item) do
    if Work.customer?(work_item, scope),
      do: :ok,
      else:
        {:error,
         {:forbidden, "Only the Customer of Work Item #{work_item.id} can create its Work Plan."}}
  end

  defp readable_by(query, %Scope{kind: :user}), do: query

  defp readable_by(query, %Scope{kind: :runner, principal: %Principal{id: id}}),
    do: where(query, [plan], plan.work_item_id == ^id or plan.parent_work_item_id == ^id)

  defp readable_by(query, %Scope{}), do: where(query, false)

  defp check_state(%{state: state}) when state in @upsert_states, do: :ok

  defp check_state(work_item) do
    {:error,
     {:rule,
      "Work Item #{work_item.id} is #{work_item.state}. You can only upsert_work_plan while it is " <>
        "#{Enum.join(@upsert_states, " or ")}."}}
  end

  defp new_work_plan(work_item) do
    %WorkPlan{
      work_order_id: work_item.work_order_id,
      work_item_id: work_item.id,
      parent_work_item_id: work_item.parent_id,
      parts: []
    }
  end

  defp save(changeset) do
    changeset =
      changeset
      |> unique_constraint(:work_item_id, error_key: :parts, message: @changed)
      |> optimistic_lock(:lock_version)

    with {:ok, work_plan} <-
           Repo.insert_or_update(changeset,
             stale_error_field: :parts,
             stale_error_message: @changed
           ),
         do: {:ok, %{work_plan | parts: Enum.sort_by(work_plan.parts, & &1.position)}}
  end
end
