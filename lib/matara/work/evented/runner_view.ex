defmodule Matara.Work.Evented.RunnerView do
  @moduledoc """
  What the runner of a Work Item reads about its own Work Item on the
  event-sourced side, all from the views.

  The view has the Work Item's title, texts, state, attempt, round of push
  back, budget and spend, the attachments it was created with, the count of
  its unread inbox entries and what its runner last reported. It names the
  customer: for a root Work Item the Work Order's customer and who submitted
  it, otherwise the customer Station's name. It carries the agent
  configuration of the Work Item's Station and profile, and for each Station
  it may supply to, how many Work Items that Station has in work. The
  bootstrap adds the Floor, the Revision and the setup of the Station.

  The extension a runner's Station declares comes with its context, which
  names the Work Order and the Work Item by their UUIDs, as extensions read
  them. It is refused once the Work Item ended, when the Station does not
  declare it, and when the runner's token has no Run.

  What wakes a runner is the state of its Work Item, the count of its unread
  inbox entries and whether it ended.
  """

  import Ecto.Query

  alias Matara.{Extensions, Floors, Repo, Revisions}
  alias Matara.Access.Scope
  alias Matara.Extensions.Extension
  alias Matara.Work.Ids

  alias Matara.Work.Views.{
    WorkItem,
    WorkItemAttachment,
    WorkItemInbox,
    WorkItemInboxEntry,
    WorkItemRunner,
    WorkOrder
  }

  @final_states ~w(accepted cancelled)

  def ended?(%{state: state}), do: to_string(state) in @final_states

  def get(scope, item) do
    item = Repo.preload(item, [:request_text, :acceptance_text, :commitment_text, :result_text])

    with {:ok, config} <-
           Revisions.agent_configuration(scope, item.station_id, item.profile) do
      runner = Repo.get(WorkItemRunner, item.id)

      {:ok,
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
         unread: unread(item.id),
         actual: runner && runner.actual,
         session: runner && runner.session,
         station: config.station,
         profile: config.profile,
         stations: with_load(config.stations)
       }
       |> Map.merge(customer(item))}
    end
  end

  def bootstrap(scope, item) do
    with {:ok, view} <- get(scope, item) do
      {floor_id, floor_name, revision_id, revision_number, setup} =
        Repo.one!(
          from work_order in WorkOrder,
            join: revision in ^Revisions.revisions(),
            on: revision.id == work_order.revision_id,
            join: floor in ^Floors.floors_including_deleted(),
            on: floor.id == revision.floor_id,
            join: station in ^Revisions.stations(),
            on: station.revision_id == revision.id and station.id == ^item.station_id,
            where: work_order.id == ^item.work_order_id,
            select: {floor.id, floor.name, revision.id, revision.number, station.setup}
        )

      {:ok,
       Map.merge(view, %{
         floor_id: floor_id,
         floor_name: floor_name,
         revision_id: revision_id,
         revision_number: revision_number,
         station: Map.put(view.station, :setup, setup)
       })}
    end
  end

  def unread(work_item_id) do
    Repo.one(
      from entry in WorkItemInboxEntry,
        join: inbox in WorkItemInbox,
        on: inbox.id == entry.work_item_id,
        where: entry.work_item_id == ^work_item_id and entry.position > inbox.read_up_to,
        select: count()
    )
  end

  def wake(item) do
    %{
      work_order_id: item.work_order_id,
      state: item.state,
      unread: unread(item.id),
      ended: ended?(item)
    }
  end

  def command_allowed(%Scope{kind: :runner, subject_id: subject_id}) do
    with {:ok, id} <- Ids.parse_work_item_id(subject_id),
         state when is_binary(state) <-
           Repo.one(from item in WorkItem, where: item.id == ^id, select: item.state) do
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

  def extension(%Scope{kind: :runner} = scope, work_item_id, identifier) do
    with true <- Extension.identifier?(identifier),
         true <- scope.subject_id == work_item_id,
         {:ok, id} <- Ids.parse_work_item_id(work_item_id),
         {:ok, assignment} <- extension_assignment(id, scope.station_id),
         {:ok, station_data} <- extension_declaration(assignment, identifier),
         {:ok, context} <- extension_context(assignment, scope.run),
         {:ok, registration} <- Extensions.resolve(identifier) do
      {:ok, Map.merge(registration, %{context: context, station_data: station_data})}
    else
      {:error, _} = error -> error
      _ -> {:error, :not_found}
    end
  end

  def extension(_scope, _work_item_id, _identifier), do: {:error, :forbidden}

  defp extension_assignment(id, station_id) do
    assignment =
      Repo.one(
        from item in WorkItem,
          join: work_order in WorkOrder,
          on: work_order.id == item.work_order_id,
          join: revision in ^Revisions.revisions(),
          on: revision.id == work_order.revision_id and revision.frozen,
          join: station in ^Revisions.stations(),
          on: station.id == item.station_id and station.revision_id == revision.id,
          join: floor in ^Floors.floors_including_deleted(),
          on: floor.id == revision.floor_id,
          where: item.id == ^id and item.station_id == ^station_id,
          select: %{
            state: item.state,
            extensions: station.extensions,
            context: %{
              "floor_id" => floor.id,
              "floor_name" => floor.name,
              "revision_id" => revision.id,
              "revision_number" => revision.number,
              "station_id" => station.id,
              "station_name" => station.name,
              "work_order_id" => work_order.id,
              "work_item_id" => item.id
            }
          }
      )

    cond do
      is_nil(assignment) -> {:error, :not_found}
      ended?(assignment) -> {:error, :item_ended}
      true -> {:ok, assignment}
    end
  end

  defp extension_declaration(assignment, identifier) do
    case Map.fetch(assignment.extensions, identifier) do
      :error -> {:error, :undeclared_extension}
      {:ok, _} = declared -> declared
    end
  end

  defp extension_context(assignment, run) when is_integer(run) do
    context =
      assignment.context
      |> Map.update!("work_order_id", &TypeID.uuid/1)
      |> Map.update!("work_item_id", &TypeID.uuid/1)
      |> Map.put("run", run)

    {:ok, context}
  end

  defp extension_context(_assignment, nil),
    do:
      {:error,
       {:rule, "The runner token has no assigned launch generation. No request was sent."}}

  defp customer(%{parent_id: nil, work_order_id: work_order_id}) do
    {customer_id, submitted_by_user_id} =
      Repo.one!(
        from work_order in WorkOrder,
          where: work_order.id == ^work_order_id,
          select: {work_order.customer_id, work_order.submitted_by_user_id}
      )

    %{
      kind: "work_order",
      customer_id: customer_id,
      submitted_by: %{kind: "person", id: submitted_by_user_id},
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
        from attachment in WorkItemAttachment,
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
      from(item in WorkItem,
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
