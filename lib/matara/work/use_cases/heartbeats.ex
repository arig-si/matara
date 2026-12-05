defmodule Matara.Work.UseCases.Heartbeats do
  import Ecto.Query
  import Matara.Repo, only: [all: 1]
  import Matara.Work.Item, only: [is_supplier: 2]

  alias Matara.{Floors, Input, Repo}
  alias Matara.Access.Scope
  alias Matara.Revisions.Revision
  alias Matara.Work.{Item, Order, Queries, Transaction}

  @max_runners 10_000
  @max_reported_run 2_147_483_647
  @sweep_batch_size 500

  def report_heartbeat(scope, floor_id, attrs) do
    with :ok <- authorize(scope, :report_heartbeat),
         {:ok, floor_id} <- Input.parse_uuid(floor_id),
         {:ok, beats} <- parse_beats(attrs),
         {:ok, orders} <- store_heartbeat(floor_id, beats) do
      Enum.each(orders, &notify_order/1)
      {:ok, %{}}
    else
      :error -> {:error, :not_found}
      {:error, _} = error -> error
    end
  end

  def report_runner_heartbeat(scope, item_id, attrs) do
    result =
      Transaction.run_on_item(scope, item_id, "runner_heartbeat", fn scope, order, item ->
        with :ok <- authorize(scope, :report_runner_heartbeat, item),
             {:ok, %{run: run}} <- Input.parse_input(attrs, run: {:at_least, 0}),
             at = DateTime.to_iso8601(DateTime.utc_now()),
             {:ok, beat} <- accepted_beat(item, [run], actual_run(item), at) do
          touch_runner(order, item, beat)
        end
      end)

    with {:ok, {item, changed?}} <- result do
      if changed?, do: notify_order(item.order_id)
      {:ok, item}
    end
  end

  defp touch_runner(order, item, beat) do
    if Item.final?(item) do
      {:ok, order, {Item.project(item), false}, [], %{}}
    else
      updated =
        item
        |> Ecto.Changeset.change(Map.put(beat, :direct_heartbeat, true))
        |> Repo.update!()

      {:ok, order, {Item.project(updated), true}, [], %{}}
    end
  end

  def sweep_silent_runners do
    silence = Queries.Heartbeats.runner_silent_after()
    now = DateTime.utc_now()

    candidates =
      from item in Item,
        where: is_nil(item.held_kind),
        where: item.state not in ^Item.final_states(),
        where: fragment("?->>'value' = 'running'", item.actual),
        where: item.silences > 0 or fragment("?->>'value' = 'running'", item.wanted),
        order_by: item.id,
        limit: @sweep_batch_size,
        select:
          struct(item, [:id, :order_id, :state, :held_kind, :actual, :wanted, :heard, :silences])

    sweep_batch(candidates, nil, now, silence)
  end

  defp parse_beats(%{"runners" => runners})
       when is_list(runners) and length(runners) <= @max_runners do
    beats =
      for %{"work_item_id" => id} = line <- runners,
          {:ok, id} <- [Input.parse_uuid(id)],
          run = Map.get(line, "run", :unknown),
          run == :unknown or (is_integer(run) and run in 0..@max_reported_run),
          reduce: %{} do
        beats -> Map.update(beats, id, [run], &[run | &1])
      end

    {:ok, beats}
  end

  defp parse_beats(_attrs),
    do: Input.invalid_input(:runners, "must be a list of at most #{@max_runners} entries")

  defp store_heartbeat(floor_id, beats) do
    Repo.transact(fn ->
      if Floors.floor_exists?(floor_id) do
        items = heartbeat_items(floor_id, Map.keys(beats))
        {:ok, store_item_beats(items, beats, DateTime.utc_now())}
      else
        {:error, :not_found}
      end
    end)
  end

  defp heartbeat_items(_scope, []), do: []

  defp heartbeat_items(floor_id, ids) do
    items =
      from item in Item,
        join: order in Order,
        on: item.order_id == order.id,
        join: revision in Revision,
        on: order.revision_id == revision.id,
        where: revision.floor_id == ^floor_id,
        where:
          item.id in ^ids and item.state not in ^Item.final_states() and not item.direct_heartbeat

    orders = from item in items, select: item.order_id

    all(
      from order in Order,
        where: order.id in subquery(orders),
        order_by: order.id,
        lock: "FOR UPDATE",
        select: order.id
    )

    all(from item in items, select: map(item, [:id, :actual, :not_responding]))
  end

  defp store_item_beats(items, beats, now) do
    at = DateTime.to_iso8601(now)

    changes =
      for item <- items,
          runs = Map.fetch!(beats, item.id),
          {:ok, beat} <- [accepted_beat(item, runs, actual_run(item) || 0, at)] do
        Map.put(beat, :id, item.id)
      end

    if changes == [] do
      []
    else
      fields = %{id: :binary_id, heard: :map, not_responding: :map}

      {_count, orders} =
        from(item in Item,
          join: beat in values(changes, fields),
          on: item.id == beat.id,
          update: [set: [heard: beat.heard, not_responding: beat.not_responding]],
          select: item.order_id
        )
        |> Repo.update_all([])

      Enum.uniq(orders)
    end
  end

  defp actual_run(item), do: Map.get(item.actual || %{}, "run", 0)

  defp accepted_beat(item, runs, actual_run, at) do
    case Enum.filter(runs, &(&1 == :unknown or &1 >= actual_run)) do
      [] ->
        {:error, :conflict}

      [run | _] = valid_runs ->
        finding = item.not_responding

        recovered? =
          finding &&
            Enum.any?(valid_runs, fn
              :unknown -> actual_run > finding["run"]
              run -> run > finding["run"]
            end)

        {:ok,
         %{
           heard: %{"at" => at, "run" => if(run == :unknown, do: nil, else: run)},
           not_responding: if(recovered?, do: nil, else: finding)
         }}
    end
  end

  defp sweep_batch(query, after_id, now, silence) do
    batch = if after_id, do: where(query, [item], item.id > ^after_id), else: query

    case all(batch) do
      [] ->
        :ok

      rows ->
        for item <- rows, decision(item, now, silence) != nil do
          judge(item, silence)
        end

        sweep_batch(query, List.last(rows).id, now, silence)
    end
  end

  defp judge(candidate, silence) do
    {:ok, changed} =
      Transaction.run(:system, "not_responding", fn ->
        with {:ok, order} <- Transaction.lock(candidate.order_id) do
          item = Repo.get!(Item, candidate.id)
          now = DateTime.utc_now()

          case decision(item, now, silence) do
            :finding -> record_finding(order, item, now)
            :forget -> forget_silences(order, item)
            nil -> {:ok, order, false, [], %{}}
          end
        end
      end)

    if changed == :forgotten, do: notify_order(candidate.order_id)
  end

  defp decision(
         %Item{held_kind: nil, actual: %{"value" => "running", "run" => run, "since" => since}} =
           item,
         now,
         silence
       ) do
    if !Item.final?(item) and item.wanted["run"] <= run do
      started = timestamp(since)
      silent_for = elapsed(now, last_activity(item.heard, run, started))

      cond do
        item.wanted["value"] == "running" and silent_for > silence ->
          :finding

        item.silences > 0 and elapsed(now, started) >= silence * 10 and silent_for <= silence ->
          :forget

        true ->
          nil
      end
    end
  end

  defp decision(_item, _now, _silence), do: nil

  defp last_activity(%{"at" => at, "run" => heard_run}, run, started)
       when heard_run in [nil, run] do
    heard = timestamp(at)
    if DateTime.after?(heard, started), do: heard, else: started
  end

  defp last_activity(_heard, _run, started), do: started

  defp record_finding(order, item, now) do
    run = item.actual["run"]
    heard_at = (item.heard || %{})["at"]
    wanted_run = run + 1
    silences = item.silences + 1

    updated = %{
      item
      | not_responding: %{
          "since" => DateTime.to_iso8601(now),
          "run" => run,
          "heard_at" => heard_at
        },
        wanted: Map.put(item.wanted, "run", wanted_run),
        silences: silences
    }

    Transaction.update_item(order, item, updated, %{
      run: run,
      heard_at: heard_at,
      wanted_run: wanted_run,
      silences: silences,
      target_station_id: item.station_id,
      refresh_wanted: true,
      previous_wanted: item.wanted
    })
  end

  defp forget_silences(order, item) do
    item |> Ecto.Changeset.change(silences: 0) |> Repo.update!()
    {:ok, order, :forgotten, [], %{}}
  end

  defp timestamp(nil), do: nil

  defp timestamp(iso) do
    {:ok, value, _offset} = DateTime.from_iso8601(iso)
    value
  end

  defp elapsed(_now, nil), do: :infinity
  defp elapsed(now, then), do: DateTime.diff(now, then, :millisecond)

  defp notify_order(order_id),
    do:
      Phoenix.PubSub.broadcast(
        Matara.PubSub,
        Queries.Heartbeats.order_heartbeat_topic(order_id),
        {:heartbeat_changed, order_id}
      )

  defp authorize(%Scope{kind: :runtime}, :report_heartbeat), do: :ok
  defp authorize(_scope, _action), do: {:error, :forbidden}

  defp authorize(scope, :report_runner_heartbeat, item) when is_supplier(scope, item), do: :ok
  defp authorize(_scope, _action, _item), do: {:error, :forbidden}
end
