defmodule Matara.Planning do
  @moduledoc false

  import Ecto.Changeset, only: [optimistic_lock: 2, unique_constraint: 3]
  import Ecto.Query

  alias Matara.Access.Scope
  alias Matara.Planning.WorkPlan
  alias Matara.Repo
  alias Matara.Work

  @upsert_states ~w(in_handoff pushed_back in_work)
  @changed "Another call changed your Work Plan at the same time, so nothing of this one was " <>
             "saved. Call upsert_work_plan again."

  def fetch_work_plan(%Scope{} = scope, work_item) do
    with :ok <- authorize(scope, work_item, "read"), do: {:ok, work_plan(work_item)}
  end

  def upsert_work_plan(%Scope{} = scope, work_item, attrs) do
    with :ok <- authorize(scope, work_item, "change"),
         :ok <- check_state(work_item) do
      work_item
      |> work_plan()
      |> WorkPlan.changeset(attrs, DateTime.utc_now(:second))
      |> save()
    end
  end

  def check_all_work_parts_ended(scope, work_item) do
    with {:ok, work_plan} <- fetch_work_plan(scope, work_item),
         do: WorkPlan.check_all_work_parts_ended(work_plan)
  end

  defp authorize(scope, work_item, action) do
    if Work.worker?(work_item, scope),
      do: :ok,
      else:
        {:error,
         {:forbidden, "Only the Worker of Work Item #{work_item.id} can #{action} its Work Plan."}}
  end

  defp check_state(%{state: state}) when state in @upsert_states, do: :ok

  defp check_state(work_item) do
    {:error,
     {:rule,
      "Work Item #{work_item.id} is #{work_item.state}. You can only upsert_work_plan while it is " <>
        "#{Enum.join(@upsert_states, " or ")}."}}
  end

  defp work_plan(work_item) do
    Repo.one(from WorkPlan, where: [work_item_id: ^work_item.id], preload: :parts) ||
      %WorkPlan{work_order_id: work_item.work_order_id, work_item_id: work_item.id, parts: []}
  end

  defp save(changeset) do
    changeset
    |> unique_constraint(:work_item_id, error_key: :parts, message: @changed)
    |> optimistic_lock(:lock_version)
    |> Repo.insert_or_update(stale_error_field: :parts, stale_error_message: @changed)
  end
end
