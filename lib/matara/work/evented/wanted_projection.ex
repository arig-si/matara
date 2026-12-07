defmodule Matara.Work.Evented.WantedProjection do
  @moduledoc """
  The background projection of the `work` partition that keeps what the
  platform wants of the runner of every Work Item, as
  `Matara.Work.Evented.Wanted` decides it, in
  `Matara.Work.Views.WorkItemWanted`. The Asks a Work Item waits on are kept
  in `Matara.Work.Views.WorkItemWantedAsk`.
  """

  import Ecto.Query

  alias Ecto.Multi
  alias Matara.EventStore.Projection
  alias Matara.Work.Evented.{Codec, Partition, Wanted}
  alias Matara.Work.Views.{WorkItemWanted, WorkItemWantedAsk}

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
      changes = Wanted.receive_event(event, at, &lookup(repo, &1))
      Enum.each(changes, &write(repo, position, &1))
      {:ok, changes}
    end)
  end

  defp lookup(repo, {:work_item, id}),
    do: repo.one(from(row in WorkItemWanted, where: row.id == ^id)) |> with_asks(repo)

  defp lookup(repo, {:children, id}),
    do: repo.all(from(row in WorkItemWanted, where: row.parent_id == ^id)) |> with_asks(repo)

  defp lookup(repo, {:ask, id}) do
    case repo.get(WorkItemWantedAsk, id) do
      nil -> nil
      ask -> %{id: ask.id, work_item_id: ask.work_item_id}
    end
  end

  defp with_asks(nil, _repo), do: nil
  defp with_asks(%WorkItemWanted{} = row, repo), do: hd(with_asks([row], repo))

  defp with_asks(rows, repo) do
    ids = Enum.map(rows, & &1.id)

    asks =
      repo.all(
        from ask in WorkItemWantedAsk,
          where: ask.work_item_id in ^ids,
          order_by: ask.position,
          select: {ask.work_item_id, ask.id}
      )
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    Enum.map(rows, fn row ->
      row
      |> Map.from_struct()
      |> Map.delete(:__meta__)
      |> Map.put(:waited_ask_ids, Map.get(asks, row.id, []))
    end)
  end

  defp write(repo, position, {:wait, ask}) do
    repo.insert!(struct(WorkItemWantedAsk, Map.put(ask, :position, position)),
      on_conflict: :nothing,
      conflict_target: :id
    )
  end

  defp write(repo, _position, {:unwait, ask_id}),
    do: repo.delete_all(from(ask in WorkItemWantedAsk, where: ask.id == ^ask_id))

  defp write(repo, _position, {:open, row}),
    do: repo.insert!(struct(WorkItemWanted, row), on_conflict: :nothing, conflict_target: :id)

  defp write(repo, _position, {:set, id, fields}),
    do:
      repo.update_all(from(row in WorkItemWanted, where: row.id == ^id),
        set: Map.to_list(fields)
      )
end
