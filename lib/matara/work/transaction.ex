defmodule Matara.Work.Transaction do
  @moduledoc false

  import Ecto.Query
  alias Matara.{Floors, History, Repo}
  alias Matara.Work.{Access, ApprovalSession, Approvals, Item, Order, Wanted}

  def run(actor, kind, operation) do
    outermost? = not Repo.in_transaction?()

    result =
      Repo.transact(fn ->
        with {:ok, order, value, events} <- command_events(kind, operation.()) do
          {value, events} = refresh_wanted(value, events)
          {value, closures} = Approvals.close_ended(order, value, events)
          events = events ++ closures
          History.append(order, actor, events)
          {:ok, {value, order.id, events}}
        end
      end)

    with {:ok, {value, order_id, events}} <- result do
      if outermost? and events != [] do
        for {_kind, item, %{to_state: state}} <- events, Item.final?(%{state: state}) do
          Item.notify_ended(item.id)
        end

        History.notify(order_id, events)
        if kind == "submitted", do: Floors.notify_change()
      end

      {:ok, value}
    end
  end

  defp command_events(kind, {:ok, order, value, items, attrs}),
    do: command_events(kind, {:ok, order, value, items, attrs, []})

  defp command_events(kind, {:ok, order, value, items, attrs, events}) do
    events =
      Enum.flat_map([{kind, items, attrs} | events], fn {kind, items, attrs} ->
        Enum.map(items, &{kind, &1, attrs})
      end)

    {:ok, order, value, events}
  end

  defp command_events(_kind, {:ok, order, value, events}), do: {:ok, order, value, events}
  defp command_events(_kind, {:error, _} = error), do: error

  defp refresh_wanted(value, events) do
    affected =
      for {_kind, item, attrs} <- events, refresh?(attrs), reduce: %{} do
        affected ->
          opts = Map.take(attrs, [:explicit_act, :previous_wanted])
          Map.update(affected, wanted_item_id(item, attrs), opts, &Map.merge(&1, opts))
      end

    {ordered, updates} =
      events
      |> Enum.reverse()
      |> Enum.reduce({[], %{}}, fn {_kind, item, attrs} = event, {ordered, updates} ->
        id = wanted_item_id(item, attrs)

        if refresh?(attrs) and not Map.has_key?(updates, id) do
          wanted_item = if id == item.id, do: item, else: Repo.get!(Item, id)
          {updated, wanted_event} = Wanted.refresh(wanted_item, Map.fetch!(affected, id))
          persist([wanted_item], [updated])

          facts = Map.take(updated, [:wanted, :held_kind, :held_detail, :silences])
          ordered = if wanted_event, do: [event, wanted_event | ordered], else: [event | ordered]
          {ordered, Map.put(updates, id, facts)}
        else
          {[event | ordered], updates}
        end
      end)

    {put_run_intent(value, updates), ordered}
  end

  defp wanted_item_id(item, attrs), do: Map.get(attrs, :wanted_item_id, item.id)

  defp refresh?(attrs), do: attrs[:refresh_wanted] == true or attrs[:explicit_act] == true

  defp put_run_intent(%{id: id, wanted: _} = item, updates),
    do: Map.merge(item, Map.get(updates, id, %{}))

  defp put_run_intent(value, _updates), do: value

  def item(scope, id, kind, operation), do: item(scope, id, kind, :own, operation)

  def item(scope, id, kind, access, operation) do
    run(scope, kind, fn ->
      with {:ok, scope} <- Access.refresh(scope),
           {:ok, item} <- Access.item_for(scope, id, access),
           {:ok, order} <- lock(item.order_id),
           {:ok, scope} <- Access.refresh(scope),
           {:ok, item} <- Access.item_for(scope, id, access) do
        operation.(scope, order, item)
      end
    end)
  end

  def lock(id) do
    case Repo.one(from o in Order, where: o.id == ^id, lock: "FOR UPDATE") do
      nil -> {:error, :not_found}
      order -> {:ok, order}
    end
  end

  def update_item(order, before, after_item, attrs) do
    changed = persist([before], [after_item])
    {:ok, order, Item.project(after_item), changed, state_change(attrs, before, after_item)}
  end

  def state_change(attrs, before, after_item) do
    attrs =
      if before.state == after_item.state do
        attrs
      else
        Map.merge(attrs, %{
          from_state: before.state,
          to_state: after_item.state,
          refresh_wanted: true
        })
      end

    if ApprovalSession.run_ended?(before, after_item),
      do: Map.put(attrs, :approval_run_ended, true),
      else: attrs
  end

  def persist(before, after_items) do
    Enum.zip_reduce(before, after_items, [], fn
      same, same, changed ->
        changed

      original, updated, changed ->
        fields = updated |> Map.from_struct() |> Map.drop([:__meta__, :id])
        changeset = Ecto.Changeset.change(original, fields)

        opts =
          if Ecto.Changeset.changed?(changeset, :setup_output_ciphertext),
            do: [log: false],
            else: []

        [Repo.update!(changeset, opts) | changed]
    end)
  end
end
