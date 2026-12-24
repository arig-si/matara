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

  def fetch_work_plan(%Scope{} = scope, work_item_id) do
    with {:ok, item} <- fetch_work_item(scope, work_item_id, "read"),
         do: {:ok, work_plan(item)}
  end

  def upsert_work_plan(%Scope{} = scope, work_item_id, %{"parts" => parts})
      when is_list(parts) and length(parts) <= @upsert_limit do
    with {:ok, item} <- fetch_work_item(scope, work_item_id, "change"),
         :ok <- check_state(item) do
      Repo.transact(fn ->
        work_plan = lock_work_plan(item)

        with {:ok, changeset} <-
               WorkPlan.upsert_parts(work_plan, parts, DateTime.utc_now(:second)),
             do: Repo.update(changeset)
      end)
    end
  end

  def upsert_work_plan(%Scope{}, _work_item_id, _attrs),
    do: Input.invalid_input(:parts, "must be an array of at most #{@upsert_limit} parts")

  def check_all_work_parts_ended(scope, work_item_id) do
    with {:ok, %{state: "in_work"} = item} <- Work.fetch_work_item(work_item_id),
         true <- Work.worker?(item, scope) do
      item |> work_plan() |> WorkPlan.check_all_work_parts_ended()
    else
      _left_to_work -> :ok
    end
  end

  defp fetch_work_item(scope, work_item_id, action) do
    with {:ok, item} <- Work.fetch_work_item(work_item_id) do
      if Work.worker?(item, scope),
        do: {:ok, item},
        else:
          {:error,
           {:forbidden, "Only the Worker of Work Item #{item.id} can #{action} its Work Plan."}}
    end
  end

  defp check_state(%{state: state}) when state in @upsert_states, do: :ok

  defp check_state(item) do
    {:error,
     {:rule,
      "Work Item #{item.id} is #{item.state}. You can only upsert_work_plan while it is " <>
        "#{Enum.join(@upsert_states, " or ")}."}}
  end

  defp work_plan(item) do
    Repo.one(from WorkPlan, where: [work_item_id: ^item.id], preload: :parts) ||
      %{new_work_plan(item) | parts: []}
  end

  defp lock_work_plan(item) do
    Repo.insert!(new_work_plan(item),
      on_conflict: :nothing,
      conflict_target: :work_item_id
    )

    Repo.one!(
      from WorkPlan,
        where: [work_item_id: ^item.id],
        lock: "FOR UPDATE",
        preload: :parts
    )
  end

  defp new_work_plan(item),
    do: %WorkPlan{work_order_id: item.work_order_id, work_item_id: item.id}
end
