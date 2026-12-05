defmodule Matara.Work.Tree do
  @moduledoc false
  import Ecto.Query
  alias Matara.{Money, Repo}
  alias Matara.Input
  alias Matara.Work.{Item, Ask, SpendReport, Transaction}

  def children(parent_id), do: from(child in Item, where: child.parent_id == ^parent_id)

  def allocation(item) do
    final_states = Item.final_states()

    held =
      Repo.one(
        from child in children(item.id),
          where: child.state not in ^final_states,
          select:
            coalesce(sum(fragment("greatest(0, ? - ?)", child.budget_nano, child.spent_nano)), 0)
      )
      |> Decimal.to_integer()

    %{
      id: item.id,
      budget_nano: item.budget_nano,
      spent_nano: item.spent_nano,
      held_nano: held,
      unallocated_nano: item.budget_nano - item.spent_nano - held
    }
  end

  def check_unallocated(parent, amount, field \\ "budget") do
    allocation = allocation(parent)

    if amount <= allocation.unallocated_nano do
      :ok
    else
      {:error,
       {:rule,
        "#{field} of #{Money.format(amount)} is more than your unallocated budget of " <>
          "#{Money.format(allocation.unallocated_nano)} (budget #{Money.format(allocation.budget_nano)}, " <>
          "spent #{Money.format(allocation.spent_nano)}, held by your open items #{Money.format(allocation.held_nano)})"}}
    end
  end

  def check_budget_increase(%{parent_id: parent_id}, delta)
      when not is_nil(parent_id) and delta > 0 do
    check_unallocated(Repo.get!(Item, parent_id), delta, "amount")
  end

  def check_budget_increase(_item, _delta), do: :ok

  def report_spend(order, item, %SpendReport{amount_nano: amount} = report) do
    before = [item | ancestors(item)]
    [target | rest] = updated = Enum.map(before, &%{&1 | spent_nano: &1.spent_nano + amount})
    own_spend = item.own_spend_nano + amount
    max = Input.max_bigint()

    if own_spend <= max and Enum.all?(updated, &(&1.spent_nano <= max)) do
      with {:ok, report} <- Repo.insert(report) do
        data = %{amount_nano: amount, spent_nano: target.spent_nano}

        {:ok, order, item, changed, attrs, events} =
          apply_budget(order, before, [%{target | own_spend_nano: own_spend} | rest], data, false)

        {:ok, order, SpendReport.receipt(item, report), changed, attrs, events}
      end
    else
      Input.invalid_input(:amount_nano, "would exceed 64-bit spend for this item or an ancestor")
    end
  end

  def check_budget(order, item, updated, attrs, opts \\ []) do
    ancestors = ancestors(item)
    apply_budget(order, [item | ancestors], [updated | ancestors], attrs, opts[:resume] == true)
  end

  defp apply_budget(order, before, updated, attrs, resume?) do
    [target | ancestors] = updated
    after_items = [budget_state(target, resume?) | Enum.map(ancestors, &budget_state(&1, false))]
    Transaction.persist(before, after_items)

    changed = for {old, new} <- Enum.zip(before, updated), old != new, do: new
    events = Enum.zip(updated, after_items) |> Enum.flat_map(&budget_event/1)

    attrs = Transaction.state_change(attrs, hd(before), target)
    {:ok, order, Item.project(hd(after_items)), changed, attrs, events}
  end

  defp budget_state(%{state: "in_work"} = item, _) when item.spent_nano >= item.budget_nano,
    do: %{item | state: "paused"}

  defp budget_state(%{state: "paused"} = item, true) when item.spent_nano < item.budget_nano,
    do: %{item | state: "in_work"}

  defp budget_state(item, _resume), do: item

  defp budget_event({%{state: state}, %{state: state}}), do: []

  defp budget_event({before, item}) do
    kind = if item.state == "paused", do: "paused", else: "resumed"

    data =
      %{actor: :system, spent_nano: item.spent_nano, budget_nano: item.budget_nano}
      |> Transaction.state_change(before, item)

    [{kind, [item], data}]
  end

  def cancel(order, target, attrs) do
    before = Repo.all(from i in Item, where: i.order_id == ^order.id, order_by: i.id)
    by_parent = Enum.group_by(before, & &1.parent_id, & &1.id)
    subtree = subtree_ids([target.id], by_parent, MapSet.new())

    cancelled = Enum.filter(before, &(MapSet.member?(subtree, &1.id) and not Item.final?(&1)))
    ids = MapSet.new(cancelled, & &1.id)
    counts = Enum.frequencies_by(cancelled, & &1.parent_id)

    after_items =
      Enum.map(before, fn item ->
        count = item.cancelled_children_count + Map.get(counts, item.id, 0)
        item = %{item | cancelled_children_count: count}

        if MapSet.member?(ids, item.id),
          do: %{item | state: "cancelled"},
          else: item
      end)

    Transaction.persist(before, after_items)
    result = Enum.find(after_items, &(&1.id == target.id))

    events =
      for {original, item} <- Enum.zip(before, after_items), MapSet.member?(ids, item.id) do
        data =
          attrs
          |> Map.merge(%{target_station_id: item.station_id, explicit_act: item.id == target.id})
          |> Transaction.state_change(original, item)

        [{"cancelled", [item], data} | Ask.close_open(item, "cancelled")]
      end
      |> Enum.concat()

    {:ok, order, Item.project(result), [], %{}, events}
  end

  defp subtree_ids([], _by_parent, ids), do: ids

  defp subtree_ids([id | rest], by_parent, ids) do
    subtree_ids(Map.get(by_parent, id, []) ++ rest, by_parent, MapSet.put(ids, id))
  end

  defp ancestors(%{parent_id: nil}), do: []

  defp ancestors(%{parent_id: parent_id}) do
    parent = Repo.get!(Item, parent_id)
    [parent | ancestors(parent)]
  end
end
