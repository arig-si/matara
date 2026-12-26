defmodule Matara.Planning do
  @moduledoc false
  @behaviour Bodyguard.Policy

  import Ecto.Query

  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Planning.Events
  alias Matara.Planning.WorkPart
  alias Matara.Planning.WorkPlan
  alias Matara.Repo
  alias Matara.Work
  alias Matara.Work.Views.WorkOrder

  @upsert_states ~w(in_handoff pushed_back in_work)

  @impl true
  def authorize(:create_work_plan, scope, work_item) do
    Work.customer?(work_item, scope) ||
      forbidden("Only the Customer of Work Item #{work_item.id} can create its Work Plan.")
  end

  def authorize(:upsert_work_plan, scope, work_item) do
    Work.worker?(work_item, scope) ||
      forbidden("Only the Worker of Work Item #{work_item.id} can change its Work Plan.")
  end

  def authorize(:subscribe_work_plans, %Scope{kind: :user}, _work_order), do: true

  def authorize(:subscribe_work_plans, _scope, work_order),
    do: forbidden("Only a user can subscribe to the Work Plans of Work Order #{work_order.id}.")

  def authorize(_action, _scope, _params), do: false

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
    with :ok <- Bodyguard.permit(__MODULE__, :subscribe_work_plans, scope, work_order),
         do: Events.subscribe(work_order)
  end

  def preload(work_plans), do: Repo.preload(work_plans, :parts)

  def fetch_work_part(%Scope{} = scope, work_item, key) do
    work_plan = get_work_plan(scope, work_item) || new_work_plan(work_item)

    WorkPlan.fetch_work_part(work_plan, key)
  end

  def create_work_plan(%Scope{} = scope, work_item, contributes_to_work_part) do
    part_id = get_in(contributes_to_work_part.id)
    work_plan = %{new_work_plan(work_item) | contributes_to_work_part_id: part_id}
    relink = [contributes_to_work_part_id: part_id, updated_at: DateTime.utc_now(:second)]

    with :ok <- Bodyguard.permit(__MODULE__, :create_work_plan, scope, work_item),
         {:ok, work_plan} <-
           Repo.insert(work_plan,
             on_conflict: [set: relink, inc: [lock_version: 1]],
             conflict_target: :work_item_id,
             returning: true
           ) do
      :ok = Events.publish(work_plan)
      {:ok, work_plan}
    end
  end

  def upsert_work_plan(%Scope{} = scope, work_item, attrs) do
    with :ok <- Bodyguard.permit(__MODULE__, :upsert_work_plan, scope, work_item),
         :ok <- check_state(work_item),
         work_plan = get_work_plan(scope, work_item) || new_work_plan(work_item),
         changeset = WorkPlan.changeset(work_plan, attrs, DateTime.utc_now(:second)),
         {:ok, work_plan} <-
           Repo.insert_or_update(changeset,
             stale_error_field: :parts,
             stale_error_message: WorkPlan.changed_message()
           ) do
      :ok = Events.publish(work_plan)
      {:ok, Repo.preload(work_plan, :parts, force: true)}
    end
  end

  def cancel_open_work_parts(%Scope{}, work_items) do
    now = DateTime.utc_now(:second)
    work_item_ids = Enum.map(work_items, & &1.id)
    open_parts = where(WorkPart, [part], part.state not in ^WorkPart.ended_states())

    {:ok, work_plans} =
      Repo.transact(fn ->
        {_count, work_plans} =
          WorkPlan
          |> where([plan], plan.work_item_id in ^work_item_ids)
          |> where([plan], plan.id in subquery(select(open_parts, [part], part.work_plan_id)))
          |> select([plan], plan)
          |> Repo.update_all(set: [updated_at: now], inc: [lock_version: 1])

        open_parts
        |> where([part], part.work_plan_id in ^Enum.map(work_plans, & &1.id))
        |> update([part],
          set: [
            state: :cancelled,
            started_at: coalesce(part.started_at, ^now),
            ended_at: ^now,
            updated_at: ^now
          ]
        )
        |> Repo.update_all([])

        {:ok, work_plans}
      end)

    Enum.each(work_plans, &Events.publish/1)
  end

  def check_all_work_parts_ended(scope, work_item) do
    case get_work_plan(scope, work_item) do
      nil -> :ok
      work_plan -> WorkPlan.check_all_work_parts_ended(work_plan)
    end
  end

  defp forbidden(message), do: {:error, {:forbidden, message}}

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
end
