defmodule Matara.Work.Queries.WorkerView do
  @moduledoc false

  import Ecto.Query

  alias Matara.Access.Scope
  alias Matara.Floors
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Work.Ids
  alias Matara.Work.UseCases
  alias Matara.Work.Views
  alias Matara.Work.WorkItemState

  def view(scope, item) do
    item = Repo.preload(item, [:request_text, :acceptance_text, :commitment_text, :result_text])

    with {:ok, config} <- Revisions.agent_configuration(scope, item.station_id, item.profile) do
      {:ok,
       Map.merge(
         %{
           work_item_id: item.id,
           work_order_id: item.work_order_id,
           title: item.title,
           request: body(item.request_text),
           acceptance: body(item.acceptance_text),
           commitment: body(item.commitment_text),
           result: body(item.result_text),
           state: item.state,
           attempt: item.attempt,
           push_back_round: item.push_back_count,
           handoff_rounds: config.handoff_rounds,
           budget_nano: item.budget_nano,
           spent_nano: item.spent_nano,
           attachments: attachments(config.floor_id, item.id),
           unread: UseCases.Inbox.unread_entry_count(item.id),
           wanted: wanted(item.id),
           station: config.station,
           profile: config.profile,
           stations: with_load(config.stations)
         },
         customer(item)
       )}
    end
  end

  def wake(item) do
    %{
      work_order_id: item.work_order_id,
      state: item.state,
      unread: UseCases.Inbox.unread_entry_count(item.id),
      wanted: wanted(item.id),
      ended: WorkItemState.ended?(item)
    }
  end

  def command_allowed(%Scope{kind: :runner, subject_id: subject_id}) do
    with {:ok, id} <- Ids.parse_work_item_id(subject_id),
         state when is_binary(state) <-
           Repo.one(from item in Views.WorkItem, where: item.id == ^id, select: item.state) do
      if state == "paused",
        do:
          {:error,
           {:rule,
            "Work Item #{subject_id} is paused because its budget ran out. Its customer must " <>
              "raise its budget above its current spend before you can make changes."}},
        else: :ok
    else
      _ -> {:error, :not_found}
    end
  end

  def command_allowed(_scope), do: :ok

  defp wanted(work_item_id) do
    case Repo.get(Views.WorkItemWanted, work_item_id) do
      nil -> nil
      row -> Views.WorkItemWanted.wanted(row)
    end
  end

  defp customer(%{parent_id: nil, work_order_id: work_order_id}) do
    {customer_id, submitted_by_user_id} =
      Repo.one!(
        from work_order in Views.WorkOrder,
          where: work_order.id == ^work_order_id,
          select: {work_order.customer_id, work_order.submitted_by_user_id}
      )

    %{
      kind: "work_order",
      customer_id: customer_id,
      submitted_by: %{kind: "user", id: submitted_by_user_id},
      customer_station_name: nil
    }
  end

  defp customer(item) do
    name =
      Repo.one(
        from station in Revisions.stations(),
          where: station.id == ^item.customer_station_id,
          select: station.name
      )

    %{kind: "work_item", customer_id: nil, submitted_by: nil, customer_station_name: name}
  end

  defp attachments(floor_id, work_item_id) do
    rows =
      Repo.all(
        from attachment in Views.WorkItemAttachment,
          where: attachment.work_item_id == ^work_item_id and attachment.kind == "input",
          order_by: attachment.position
      )

    digests = for %{file_sha256: digest} when is_binary(digest) <- rows, do: digest
    files = if digests == [], do: %{}, else: Floors.file_metadata_by_digest(floor_id, digests)

    Enum.map(rows, fn
      %{file_sha256: nil} = row -> %{label: row.label, url: row.url}
      row -> %{label: row.label, file: Map.fetch!(files, row.file_sha256)}
    end)
  end

  defp with_load([]), do: []

  defp with_load(stations) do
    ids = Enum.map(stations, & &1.id)

    loads =
      from(item in Views.WorkItem,
        where: item.station_id in ^ids and item.state == "in_work",
        group_by: item.station_id,
        select: {item.station_id, count()}
      )
      |> Repo.all()
      |> Map.new()

    Enum.map(stations, fn station ->
      station
      |> Map.take([:name, :title, :job, :profiles])
      |> Map.put(:load, Map.get(loads, station.id, 0))
    end)
  end

  defp body(nil), do: nil
  defp body(text), do: text.body
end
