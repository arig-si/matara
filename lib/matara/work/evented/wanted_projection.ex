defmodule Matara.Work.Evented.WantedProjection do
  @moduledoc """
  The background projection of the `work` partition that keeps what the
  platform wants of the runner of every Work Item, as
  `Matara.Work.Evented.Wanted` decides it, in
  `Matara.Work.Views.WorkItemWanted`. The Asks a Work Item waits on are kept
  in `Matara.Work.Views.WorkItemWantedAsk`, each at the position of the event
  that asked it, the `event_number` in the partition, so the oldest is first.

  For each event it loads the rows of the Work Order the event belongs to,
  with the Asks they wait on, and writes the rows that differ after it. A
  Runner's event names only its Work Item, so its Work Order is the one of
  that Work Item's row.
  """

  import Ecto.Query

  alias Ecto.Multi
  alias Matara.EventStore.Projection
  alias Matara.Work.Evented.{Codec, Partition, Wanted}
  alias Matara.Work.Views.{WorkItemWanted, WorkItemWantedAsk}

  @fields WorkItemWanted.__schema__(:fields) -- [:id]

  def projection do
    %Projection{
      name: "work_item_wanted",
      partition: Partition.name(),
      decode: &{&1.event_number, &1.created_at, Codec.decode(&1)},
      handle: &handle/2
    }
  end

  defp handle(multi, {position, at, event}) do
    Multi.run(multi, :wanted, fn repo, _changes ->
      case work_order_id(repo, event) do
        nil ->
          {:ok, []}

        work_order_id ->
          before = rows(repo, work_order_id)
          after_event = Wanted.receive_event(event, at, before)
          {:ok, Enum.flat_map(after_event, &write(repo, position, before, &1))}
      end
    end)
  end

  defp work_order_id(_repo, %{work_order_id: id}) when not is_nil(id), do: id

  defp work_order_id(repo, %{work_item_id: id}) when not is_nil(id),
    do: repo.one(from(row in WorkItemWanted, where: row.id == ^id, select: row.work_order_id))

  defp work_order_id(_repo, _event), do: nil

  defp rows(repo, work_order_id) do
    rows = repo.all(from(row in WorkItemWanted, where: row.work_order_id == ^work_order_id))

    asks =
      repo.all(
        from ask in WorkItemWantedAsk,
          where: ask.work_item_id in ^Enum.map(rows, & &1.id),
          order_by: ask.position,
          select: {ask.work_item_id, ask.id}
      )
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    Map.new(rows, fn row ->
      fields =
        row |> Map.take([:id | @fields]) |> Map.put(:waited_ask_ids, Map.get(asks, row.id, []))

      {row.id, fields}
    end)
  end

  defp write(repo, position, before, {id, row}) do
    old = before[id]
    write_asks(repo, position, id, (old && old.waited_ask_ids) || [], row.waited_ask_ids)

    cond do
      is_nil(old) ->
        repo.insert!(struct(WorkItemWanted, Map.take(row, [:id | @fields])))
        [id]

      Map.take(old, @fields) != Map.take(row, @fields) ->
        repo.update_all(from(r in WorkItemWanted, where: r.id == ^id),
          set: Enum.to_list(Map.take(row, @fields))
        )

        [id]

      true ->
        []
    end
  end

  defp write_asks(repo, position, id, old, new) do
    for ask_id <- new -- old,
        do: repo.insert!(%WorkItemWantedAsk{id: ask_id, work_item_id: id, position: position})

    case old -- new do
      [] -> :ok
      gone -> repo.delete_all(from(ask in WorkItemWantedAsk, where: ask.id in ^gone))
    end
  end
end
