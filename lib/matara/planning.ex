defmodule Matara.Planning do
  @moduledoc false

  import Ecto.Query

  alias Matara.Access.Scope
  alias Matara.Input
  alias Matara.Planning.WorkPlan
  alias Matara.Repo
  alias Matara.Work

  @upsert_limit 100
  @upsert_states ~w(in_handoff pushed_back in_work)

  def fetch_work_plan(%Scope{} = scope, work_item) do
    with :ok <- authorize(scope, work_item, "read"), do: {:ok, work_plan(work_item)}
  end

  def upsert_work_plan(%Scope{} = scope, work_item, %{"parts" => parts})
      when is_list(parts) and length(parts) <= @upsert_limit do
    with :ok <- authorize(scope, work_item, "change"),
         :ok <- check_state(work_item) do
      Repo.transact(fn ->
        work_plan = lock_work_plan(work_item)

        with {:ok, changeset} <-
               WorkPlan.upsert_parts(work_plan, parts, DateTime.utc_now(:second)),
             do: Repo.update(changeset)
      end)
    end
  end

  def upsert_work_plan(%Scope{}, _work_item, _attrs),
    do: Input.invalid_input(:parts, "must be an array of at most #{@upsert_limit} parts")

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
      %{new_work_plan(work_item) | parts: []}
  end

  defp lock_work_plan(work_item) do
    Repo.insert!(new_work_plan(work_item),
      on_conflict: :nothing,
      conflict_target: :work_item_id
    )

    Repo.one!(
      from WorkPlan,
        where: [work_item_id: ^work_item.id],
        lock: "FOR UPDATE",
        preload: :parts
    )
  end

  defp new_work_plan(work_item),
    do: %WorkPlan{work_order_id: work_item.work_order_id, work_item_id: work_item.id}
end
