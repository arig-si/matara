defmodule Matara.Work.UseCases.WorkerViews do
  @moduledoc false

  import Ecto.Query

  alias Matara.Floors
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Work.Queries
  alias Matara.Work.UseCases
  alias Matara.Work.Views
  alias Matara.Work.WorkItemState

  def fetch_worker_view(scope, work_item_id) do
    with {:ok, item} <- UseCases.WorkItems.authorize_read(scope, :read_worker_view, work_item_id),
         do: view(scope, item)
  end

  def fetch_worker_wake(scope, work_item_id) do
    with {:ok, item} <- UseCases.WorkItems.authorize_read(scope, :read_wake, work_item_id),
         {:ok, inbox} <- Repo.fetch(Views.WorkItemInbox, item.id),
         do: {:ok, wake(inbox)}
  end

  defp view(scope, item) do
    item = Repo.preload(item, [:request_text, :acceptance_text, :commitment_text, :result_text])

    with {:ok, config} <- Revisions.agent_configuration(scope, item.station_id) do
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
           unread: unread_count(item.id),
           station: config.station,
           stations: Enum.map(config.stations, &Map.take(&1, [:id, :name, :title, :job]))
         },
         customer(item)
       )}
    end
  end

  defp wake(inbox) do
    %{
      work_order_id: inbox.work_order_id,
      state: to_string(inbox.state),
      unread: unread_count(inbox.id),
      waits_for: open_children_count(inbox.id) + open_asks_count(inbox.id),
      waiting_children: waiting_children(inbox.id),
      ended: WorkItemState.ended?(inbox)
    }
  end

  defp open_children_count(work_item_id) do
    Repo.aggregate(
      from(child in Queries.WorkItems.children(work_item_id),
        where: child.state in ~w(in_handoff in_work paused)
      ),
      :count
    )
  end

  defp open_asks_count(work_item_id) do
    Repo.aggregate(
      from(ask in Views.Ask,
        where: ask.asking_work_item_id == ^work_item_id and ask.state == :open and ask.wait
      ),
      :count
    )
  end

  defp waiting_children(work_item_id) do
    Repo.all(
      from child in Queries.WorkItems.children(work_item_id),
        where: child.state in ~w(pushed_back in_review),
        order_by: child.id,
        select: %{work_item_id: child.id, title: child.title, state: child.state}
    )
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
    name = UseCases.WorkOrders.station_names(item.work_order_id)[item.customer_station_id]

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

  defp body(nil), do: nil
  defp body(text), do: text.body

  defp unread_count(work_item_id),
    do: work_item_id |> Queries.Inbox.unread_entries() |> Repo.aggregate(:count)
end
