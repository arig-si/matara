defmodule Matara.Work.UseCases.Runs do
  import Ecto.Query
  import Matara.Work.Access, only: [supplier: 2]

  alias Matara.{Extensions, Inbox, Repo, Revisions}
  alias Matara.Access.Scope
  alias Matara.Extensions.Extension
  alias Matara.Floors.Floor
  alias Matara.Revisions.{Revision, Station}
  alias Matara.Work.{Access, Attachments, Item, Order, Queries, Transaction}

  def agent_bootstrap(scope, item_id) do
    with {:ok, view} <- agent_view(scope, item_id) do
      {floor_id, floor_name, revision_id, revision_number, setup} =
        Repo.one!(
          from order in Order,
            join: revision in Revision,
            on: order.revision_id == revision.id,
            join: floor in Floor,
            on: revision.floor_id == floor.id,
            join: station in Station,
            on: station.revision_id == revision.id and station.id == ^view.station.id,
            where: order.id == ^view.order_id,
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

  def agent_view(scope, item_id) do
    with {:ok, item} <- Access.item(scope, item_id),
         :ok <- supplier(scope, item),
         {:ok, config} <- Revisions.agent_configuration(scope, item.station_id, item.profile) do
      %{attachments: attachments} = Attachments.history_detail(config.floor_id, item.attachments)

      fields =
        Map.take(item, [
          :title,
          :request,
          :acceptance,
          :state,
          :attempt,
          :commitment,
          :result,
          :order_id,
          :budget_nano,
          :spent_nano,
          :actual,
          :session
        ])

      {:ok,
       Map.merge(fields, %{
         work_item_id: item.id,
         handoff_rounds: config.handoff_rounds,
         push_back_round: item.push_back_count,
         pending: Inbox.pending(item),
         attachments: attachments,
         station: config.station,
         profile: config.profile,
         stations: with_station_load(config.stations)
       })
       |> Map.merge(agent_customer(item))}
    end
  end

  defp agent_customer(%{parent_id: nil, order_id: order_id}) do
    order = Queries.Orders.project_order(order_id)

    %{
      kind: "work_order",
      customer_id: order.customer_id,
      submitted_by: order.submitted_by,
      customer_station_name: nil
    }
  end

  defp agent_customer(item) do
    name =
      if item.customer_station_id do
        Repo.one(from s in Station, where: s.id == ^item.customer_station_id, select: s.name)
      end

    %{kind: "work_item", customer_id: nil, submitted_by: nil, customer_station_name: name}
  end

  def extension_for_runner(scope, item_id, identifier) do
    with :ok <- Access.extension_runner(scope),
         true <- Extension.identifier?(identifier),
         %Scope{subject_id: ^item_id, station_id: station_id, run: run} <- scope,
         {:ok, assignment} <- extension_assignment(item_id, station_id),
         {:ok, station_data} <- extension_declaration(assignment, identifier),
         {:ok, context} <- extension_context(assignment, run),
         {:ok, registration} <- Extensions.resolve(identifier) do
      {:ok, Map.merge(registration, %{context: context, station_data: station_data})}
    else
      {:error, _} = error -> error
      _ -> {:error, :not_found}
    end
  end

  defp extension_assignment(item_id, station_id) do
    assignment =
      Repo.one(
        from item in Item,
          where: item.id == ^item_id and item.station_id == ^station_id,
          join: order in Order,
          on: order.id == item.order_id,
          join: revision in Revision,
          on: revision.id == order.revision_id and revision.frozen,
          join: station in Station,
          on: station.id == item.station_id and station.revision_id == revision.id,
          join: floor in Floor,
          on: floor.id == revision.floor_id,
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
              "work_order_id" => order.id,
              "work_item_id" => item.id
            }
          }
      )

    case assignment do
      nil -> {:error, :not_found}
      data -> if Item.final?(data), do: {:error, :item_ended}, else: {:ok, data}
    end
  end

  defp extension_declaration(assignment, identifier) do
    case Map.fetch(assignment.extensions, identifier) do
      :error -> {:error, :undeclared_extension}
      {:ok, _} = declared -> declared
    end
  end

  defp extension_context(assignment, run) when is_integer(run),
    do: {:ok, Map.put(assignment.context, "run", run)}

  defp extension_context(_assignment, nil) do
    {:error, {:rule, "The runner token has no assigned launch generation. No request was sent."}}
  end

  defp with_station_load([]), do: []

  defp with_station_load(stations) do
    ids = Enum.map(stations, & &1.id)

    loads =
      from(item in Item,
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

  def park_runner(scope, item_id) do
    Transaction.item(scope, item_id, "runner_parked", fn scope, order, item ->
      with :ok <- supplier(scope, item) do
        if not Item.final?(item) and is_nil(Item.parked_since(item)) do
          save_parked(item, %{
            "run" => item.wanted["run"],
            "since" => DateTime.to_iso8601(DateTime.utc_now())
          })
        end

        {:ok, order, nil, [], %{}}
      end
    end)
  end

  def clear_parked(scope, item_id) do
    Transaction.item(scope, item_id, "runner_unparked", fn scope, order, item ->
      with :ok <- supplier(scope, item) do
        item = if item.state == "paused", do: item, else: save_parked(item, nil)
        {:ok, order, item, [], %{}}
      end
    end)
  end

  def save_parked(%{parked: parked} = item, parked), do: item

  def save_parked(item, parked),
    do: item |> Ecto.Changeset.change(parked: parked) |> Repo.update!()
end
