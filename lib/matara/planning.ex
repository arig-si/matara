defmodule Matara.Planning do
  @moduledoc false

  import Ecto.Changeset, only: [optimistic_lock: 2, unique_constraint: 3]
  import Ecto.Query

  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Planning.Events
  alias Matara.Planning.WorkPlan
  alias Matara.Repo
  alias Matara.Work
  alias Matara.Work.Views.WorkOrder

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

  def list_work_plans(%Scope{} = scope, %WorkOrder{} = work_order),
    do:
      WorkPlan
      |> readable_by(scope)
      |> where(work_order_id: ^work_order.id)
      |> order_by(:id)
      |> preload(:parts)
      |> Repo.all()

  def subscribe_work_plans(%Scope{} = scope, %WorkOrder{} = work_order) do
    with :ok <- authorize_subscriber(scope, work_order), do: Events.subscribe(work_order)
  end

  def fetch_work_part(%Scope{} = scope, work_item, key) do
    work_plan = get_work_plan(scope, work_item) || new_work_plan(work_item)

    WorkPlan.fetch_work_part(work_plan, key)
  end

  def create_work_plan(%Scope{} = scope, work_item, contributes_to_work_part) do
    part_id = get_in(contributes_to_work_part.id)
    work_plan = %{new_work_plan(work_item) | contributes_to_work_part_id: part_id}
    relink = [contributes_to_work_part_id: part_id, updated_at: DateTime.utc_now(:second)]

    with :ok <- authorize_customer(scope, work_item),
         {:ok, work_plan} <-
           Repo.insert(work_plan,
             on_conflict: [set: relink, inc: [lock_version: 1]],
             conflict_target: :work_item_id,
             returning: true
           ) do
      work_plan = Repo.preload(work_plan, :parts, force: true)
      :ok = Events.publish(work_plan)
      {:ok, work_plan}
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

  defp authorize_subscriber(%Scope{kind: :user}, _work_order), do: :ok

  defp authorize_subscriber(%Scope{}, work_order),
    do:
      {:error,
       {:forbidden, "Only a user can subscribe to the Work Plans of Work Order #{work_order.id}."}}

  defp readable_by(query, %Scope{kind: :user}), do: query

  defp readable_by(query, %Scope{kind: :worker, principal: %Principal{id: id}}),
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
           ) do
      work_plan = %{work_plan | parts: Enum.sort_by(work_plan.parts, & &1.position)}
      :ok = Events.publish(work_plan)
      {:ok, work_plan}
    end
  end
end
