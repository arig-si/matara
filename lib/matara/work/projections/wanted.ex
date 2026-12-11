defmodule Matara.Work.Projections.Wanted do
  @moduledoc false

  import Ecto.Query

  alias Ecto.Multi
  alias Matara.EventStore.Projection
  alias Matara.Work.Codec
  alias Matara.Work.History
  alias Matara.Work.Partition
  alias Matara.Work.Views.WorkItemWanted
  alias Matara.Work.Views.WorkItemWantedAddressedAsk
  alias Matara.Work.Views.WorkItemWantedAsk
  alias Matara.Work.Wanted

  @fields WorkItemWanted.__schema__(:fields) -- [:id]

  def projection do
    %Projection{
      name: "work_item_wanted",
      partition: Partition.name(),
      decode: &{&1.event_number, &1.created_at, Codec.decode(&1)},
      handle: &handle/2,
      after_commit: &after_commit/1
    }
  end

  defp handle(multi, {position, at, event}) do
    Multi.run(multi, :wanted, fn repo, _changes ->
      case work_order_id(repo, event) do
        nil ->
          {:ok, nil}

        work_order_id ->
          before = rows(repo, work_order_id)
          after_event = Wanted.receive_event(event, at, before)
          changed = Enum.flat_map(after_event, &write(repo, position, before, &1))
          {:ok, if(changed != [], do: work_order_id)}
      end
    end)
  end

  defp after_commit(%{wanted: nil}), do: :ok
  defp after_commit(%{wanted: work_order_id}), do: History.notify(work_order_id)

  defp work_order_id(_repo, %{work_order_id: id}) when not is_nil(id), do: id

  defp work_order_id(repo, %{work_item_id: id}) when not is_nil(id),
    do: repo.one(from(row in WorkItemWanted, where: row.id == ^id, select: row.work_order_id))

  defp work_order_id(_repo, _event), do: nil

  defp rows(repo, work_order_id) do
    rows = repo.all(from(row in WorkItemWanted, where: row.work_order_id == ^work_order_id))

    ids = Enum.map(rows, & &1.id)
    waited = asks(repo, WorkItemWantedAsk, ids)
    addressed = asks(repo, WorkItemWantedAddressedAsk, ids)

    Map.new(rows, fn row ->
      fields =
        row
        |> Map.take([:id | @fields])
        |> Map.put(:waited_ask_ids, Map.get(waited, row.id, []))
        |> Map.put(:addressed_ask_ids, Map.get(addressed, row.id, []))

      {row.id, fields}
    end)
  end

  defp asks(repo, schema, ids) do
    from(ask in schema,
      where: ask.work_item_id in ^ids,
      order_by: ask.position,
      select: {ask.work_item_id, ask.id}
    )
    |> repo.all()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  defp write(repo, position, before, {id, row}) do
    old = before[id]
    write_asks(repo, WorkItemWantedAsk, position, id, old[:waited_ask_ids], row.waited_ask_ids)

    write_asks(
      repo,
      WorkItemWantedAddressedAsk,
      position,
      id,
      old[:addressed_ask_ids],
      row.addressed_ask_ids
    )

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

  defp write_asks(repo, schema, position, id, old, new) do
    old = old || []

    for ask_id <- new -- old,
        do: repo.insert!(struct(schema, id: ask_id, work_item_id: id, position: position))

    case old -- new do
      [] -> :ok
      gone -> repo.delete_all(from(ask in schema, where: ask.id in ^gone))
    end
  end
end
