defmodule Matara.Work.UseCases.WorkItems do
  @moduledoc false

  import Ecto.Query

  alias Matara.Access.Scope
  alias Matara.Floors
  alias Matara.Ids
  alias Matara.Page
  alias Matara.Repo
  alias Matara.Repositories
  alias Matara.Revisions
  alias Matara.Work
  alias Matara.Work.Events.Attachment
  alias Matara.Work.Events.WorkItemAccepted
  alias Matara.Work.Events.WorkItemCancelled
  alias Matara.Work.Queries
  alias Matara.Work.Text
  alias Matara.Work.UseCases
  alias Matara.Work.Views
  alias Matara.Work.Worker
  alias Matara.Work.WorkOrder
  alias Matara.Work.WorkOrder.Params

  @actions %{
    "commit" => {__MODULE__, :commit_work_item},
    "push_back" => {__MODULE__, :push_back_work_item},
    "amend" => {__MODULE__, :amend_work_item},
    "return" => {__MODULE__, :return_work_item},
    "accept" => {__MODULE__, :accept_work_item},
    "reject" => {__MODULE__, :reject_work_item},
    "cancel" => {__MODULE__, :cancel_work_item},
    "change_budget" => {__MODULE__, :change_budget}
  }

  def get_work_item!(%Scope{} = scope, id) do
    item = Views.WorkItem |> Queries.WorkItems.readable_by(scope) |> Repo.get!(id)
    Repo.preload(item, Queries.WorkItems.preloads())
  end

  def list_work_items(scope, work_order_id, page) do
    with {:ok, %{id: id}} <-
           UseCases.WorkOrders.authorize_work_order(scope, :list_work_items, work_order_id) do
      Views.WorkItem
      |> where([item], item.work_order_id == ^id)
      |> paginate_work_items(page)
    end
  end

  def list_children(scope, parent_id, page) do
    with {:ok, parent} <- authorize_read(scope, :list_children, parent_id),
         do: parent.id |> Queries.WorkItems.children() |> paginate_work_items(page)
  end

  def get_budget(scope, work_item_id) do
    with {:ok, item} <- authorize_read(scope, :get_budget, work_item_id),
         do: {:ok, budget(item)}
  end

  def list_troubled_work_items(
        scope,
        work_order_id,
        page,
        other_troubled_ids \\ Queries.WorkItems.no_other_troubled_ids()
      ) do
    with {:ok, %{id: id}} <-
           UseCases.WorkOrders.authorize_work_order(
             scope,
             :list_troubled_work_items,
             work_order_id
           ),
         {:ok, page} <-
           id
           |> Queries.WorkItems.troubled(other_troubled_ids)
           |> Page.paginate(:id, page, & &1, Ids.work_item_id_format()) do
      page = with_blockers(page)
      {:ok, %{page | next_after: page.next_after && to_string(page.next_after)}}
    end
  end

  defp allocation(item) do
    held =
      from(child in Queries.WorkItems.children(item.id),
        where: is_nil(child.ended_at),
        select: {child.budget_nano, child.spent_nano}
      )
      |> Repo.all()
      |> Enum.map(fn {budget, spent} -> max(0, budget - spent) end)
      |> Enum.sum()

    %{
      budget_nano: item.budget_nano,
      spent_nano: item.spent_nano,
      held_nano: held,
      unallocated_nano: item.budget_nano - item.spent_nano - held
    }
  end

  defp budget(item) do
    names = UseCases.WorkOrders.station_names(item.work_order_id)

    children =
      from(child in Queries.WorkItems.children(item.id),
        order_by: child.id,
        select: {child.station_id, map(child, [:id, :title, :budget_nano, :spent_nano, :state])}
      )
      |> Repo.all()
      |> Enum.map(fn {station_id, child} ->
        Map.put(child, :supplier, Map.fetch!(names, station_id))
      end)

    %{allocation: allocation(item), children: children}
  end

  defp with_blockers(%{data: rows} = page) do
    items = rows |> Enum.map(& &1.item) |> Repo.preload(:blockers)

    data =
      Enum.zip_with(rows, items, fn row, item ->
        row |> Map.delete(:item) |> Map.put(:blockers, item.blockers)
      end)

    %{page | data: data}
  end

  def ended_by(%type{} = event) when type in [WorkItemAccepted, WorkItemCancelled] do
    root? =
      Repo.exists?(
        from work_order in Views.WorkOrder,
          where:
            work_order.id == ^event.work_order_id and
              work_order.root_work_item_id == ^event.work_item_id
      )

    if root?, do: {:work_order, event.work_order_id}, else: {:work_item, event.work_item_id}
  end

  def ended_by(_event), do: nil

  def commit_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.commit_work_item(attrs),
         {:ok, params} <- authorize_work_item(scope, :commit, work_item_id, params) do
      {params, texts} = Text.refer(params, params.work_order_id, [:understanding])
      append(params.work_order_id, &WorkOrder.commit_work_item(&1, params), texts, opts)
    end
  end

  def push_back_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.push_back_work_item(attrs),
         {:ok, params} <- authorize_work_item(scope, :push_back, work_item_id, params) do
      {params, texts} = Text.refer(params, params.work_order_id, [:reasons])
      append(params.work_order_id, &WorkOrder.push_back_work_item(&1, params), texts, opts)
    end
  end

  def amend_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.amend_work_item(attrs),
         {:ok, params} <- authorize_work_item(scope, :amend, work_item_id, params) do
      {params, texts} =
        params
        |> Map.put(:amended_by_user_id, user_id(scope))
        |> Text.refer(params.work_order_id, [:reply, :request, :acceptance])

      append(params.work_order_id, &WorkOrder.amend_work_item(&1, params), texts, opts)
    end
  end

  def return_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.return_work_item(attrs),
         {:ok, item} <- authorize_item(scope, :return, work_item_id),
         {:ok, attachments} <- UseCases.Attachments.references(attachment_entries(attrs)),
         {:ok, bundles} <- deliverable_bundles(item) do
      {params, texts} =
        params
        |> Map.merge(%{work_item_id: item.id, attachments: attachments, bundles: bundles})
        |> Text.refer(item.work_order_id, [:result])

      append(item.work_order_id, &WorkOrder.return_work_item(&1, params), texts, opts)
    end
  end

  def accept_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.accept_work_item(attrs),
         {:ok, params} <- authorize_work_item(scope, :accept, work_item_id, params) do
      params = Map.put(params, :accepted_by_user_id, user_id(scope))
      append(params.work_order_id, &WorkOrder.accept_work_item(&1, params), %{}, opts)
    end
  end

  def reject_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.reject_work_item(attrs),
         {:ok, params} <- authorize_work_item(scope, :reject, work_item_id, params) do
      {params, texts} =
        params
        |> Map.put(:rejected_by_user_id, user_id(scope))
        |> Text.refer(params.work_order_id, [:reason])

      append(params.work_order_id, &WorkOrder.reject_work_item(&1, params), texts, opts)
    end
  end

  def cancel_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.cancel_work_item(attrs),
         {:ok, params} <- authorize_work_item(scope, :cancel, work_item_id, params) do
      {params, texts} =
        params
        |> Map.put(:cancelled_by_user_id, user_id(scope))
        |> Text.refer(params.work_order_id, [:reason])

      append(params.work_order_id, &WorkOrder.cancel_work_item(&1, params), texts, opts)
    end
  end

  def create_child(scope, parent_id, attrs) do
    with {:ok, work_order, _version} <- create_child_work_item(scope, parent_id, attrs),
         {:ok, parent_id} <- Ids.parse_work_item_id(parent_id) do
      child_id = List.last(work_order.work_items[parent_id].child_ids)
      {:ok, Views.WorkItem |> Repo.get!(child_id) |> Repo.preload(Queries.WorkItems.preloads())}
    end
  end

  def create_child_work_item(scope, parent_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.create_child_work_item(attrs),
         {:ok, parent} <- authorize_item(scope, :create_child, parent_id),
         parent = Repo.preload(parent, :work_order),
         {:ok, attachments} <- UseCases.Attachments.references(attachment_entries(attrs)),
         {:ok, station_id} <-
           Revisions.find_station_id_for_handoff(
             parent.work_order.revision_id,
             parent.station_id,
             target(params)
           ),
         {:ok, profile} <-
           Revisions.select_profile(parent.work_order.revision_id, station_id, params.profile) do
      {params, texts} =
        params
        |> Map.drop([:supplier, :supplying_station_id])
        |> Map.merge(%{
          work_item_id: parent.id,
          work_order_id: parent.work_order_id,
          child_work_item_id: Ids.new_work_item_id(),
          station_id: station_id,
          profile: profile,
          attachments: attachments
        })
        |> Text.refer(parent.work_order_id, [:request, :acceptance])

      append(parent.work_order_id, &WorkOrder.create_child_work_item(&1, params), texts, opts)
    end
  end

  def assign_worker(scope, work_item_id, worker) do
    with {:ok, item} <- Repo.fetch(Views.WorkItem, work_item_id),
         :ok <- Bodyguard.permit(Work, :assign_worker, scope, item) do
      params = %{work_item_id: item.id, worker: worker}
      append(item.work_order_id, &WorkOrder.assign_worker(&1, params), %{}, [])
    end
  end

  def raise_blocker(scope, work_item_id, attrs) do
    with {:ok, params} <- Params.raise_blocker(attrs),
         {:ok, item} <- Repo.fetch(Views.WorkItem, work_item_id),
         :ok <- Bodyguard.permit(Work, :raise_blocker, scope, item) do
      params = %{
        blocker_id: params.id || Ids.new_blocker_id(),
        work_item_id: item.id,
        reason: params.reason,
        detail: params.detail,
        raised_by: Worker.principal(scope),
        raised_at: DateTime.utc_now()
      }

      append(item.work_order_id, &WorkOrder.raise_blocker(&1, params), %{}, [])
    end
  end

  def clear_blocker(scope, work_item_id, blocker_id, attrs) do
    with {:ok, params} <- Params.clear_blocker(attrs),
         {:ok, item} <- Repo.fetch(Views.WorkItem, work_item_id),
         {:ok, blocker_id} <- find_blocker_id(blocker_id),
         :ok <- Bodyguard.permit(Work, :clear_blocker, scope, item) do
      {params, texts} =
        params
        |> Map.merge(%{
          blocker_id: blocker_id,
          work_item_id: item.id,
          cleared_by_user_id: user_id(scope),
          cleared_by: Worker.principal(scope),
          cleared_at: DateTime.utc_now()
        })
        |> Text.refer(item.work_order_id, [:reason])

      append(item.work_order_id, &WorkOrder.clear_blocker(&1, params), texts, [])
    end
  end

  def get_blocker(scope, work_item_id, blocker_id) do
    with {:ok, item} <-
           Views.WorkItem |> Queries.WorkItems.readable_by(scope) |> Repo.fetch(work_item_id),
         {:ok, blocker_id} <- find_blocker_id(blocker_id),
         %Views.Blocker{} = blocker <-
           Repo.get_by(Views.Blocker, id: blocker_id, work_item_id: item.id) do
      {:ok, blocker}
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  def report_spend(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.report_spend(attrs),
         {:ok, params} <- authorize_work_item(scope, :report_spend, work_item_id, params),
         do: append(params.work_order_id, &WorkOrder.report_spend(&1, params), %{}, opts)
  end

  def change_budget(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.change_budget(attrs),
         {:ok, params} <- authorize_work_item(scope, :change_budget, work_item_id, params),
         :ok <- check_budget_change(scope, params.delta_nano) do
      params = Map.put(params, :changed_by_user_id, user_id(scope))
      append(params.work_order_id, &WorkOrder.change_budget(&1, params), %{}, opts)
    end
  end

  def act(scope, work_item_id, action, attrs) when is_map_key(@actions, action) do
    {module, function} = @actions[action]

    with {:ok, _state, _version} <- apply(module, function, [scope, work_item_id, attrs]),
         do: acted_work_item(work_item_id)
  end

  def act(_scope, _work_item_id, _action, _attrs), do: {:error, :conflict}

  def acted_work_item(work_item_id) do
    {:ok, Views.WorkItem |> Repo.get!(work_item_id) |> Repo.preload(Queries.WorkItems.preloads())}
  end

  def user_id(%Scope{kind: :user, subject_id: id}), do: id
  def user_id(_scope), do: nil

  defp append(id, action, texts, opts), do: UseCases.WorkOrders.append(id, action, texts, opts)

  defp find_blocker_id(id) do
    case Ids.parse_blocker_id(id) do
      {:ok, id} -> {:ok, id}
      :error -> {:error, :not_found}
    end
  end

  defp paginate_work_items(query, page) do
    with {:ok, page} <- Page.paginate(query, :id, page, & &1, Ids.work_item_id_format()) do
      {:ok,
       %{
         page
         | data: Repo.preload(page.data, Queries.WorkItems.preloads()),
           next_after: page.next_after && to_string(page.next_after)
       }}
    end
  end

  def authorize_read(scope, action, work_item_id) do
    with {:ok, item} <-
           Views.WorkItem |> Queries.WorkItems.readable_by(scope) |> Repo.fetch(work_item_id),
         :ok <- Bodyguard.permit(Work, action, scope, item),
         do: {:ok, item}
  end

  defp authorize_item(scope, action, work_item_id) do
    with {:ok, item} <- Repo.fetch(Views.WorkItem, work_item_id),
         :ok <- Bodyguard.permit(Work, action, scope, item),
         do: {:ok, item}
  end

  defp authorize_work_item(scope, action, work_item_id, params) do
    with {:ok, found} <- authorize_item(scope, action, work_item_id) do
      found = Repo.preload(found, :work_order)

      {:ok,
       Map.merge(params, %{
         work_item_id: found.id,
         work_order_id: found.work_order_id,
         handoff_rounds: Revisions.handoff_rounds(scope, found.work_order.revision_id)
       })}
    end
  end

  defp deliverable_bundles(%{parent_id: nil} = item) do
    %{work_order: %{id: id, floor_id: floor_id}} = Repo.preload(item, :work_order)
    Repositories.with_deliverable_bundles(to_string(id), &record_bundles(floor_id, &1))
  end

  defp deliverable_bundles(_child), do: {:ok, []}

  defp record_bundles(floor_id, batch) do
    with {:ok, files} <- Repo.transact(fn -> Floors.record_files(floor_id, batch) end) do
      bundles =
        for {%{name: name}, file} <- files,
            do: %Attachment{label: name <> ".bundle", file_sha256: file.sha256}

      {:ok, bundles}
    end
  end

  defp attachment_entries(attrs), do: Map.get(attrs, "attachments", [])

  defp target(%{supplier: name}) when is_binary(name), do: {:name, name}
  defp target(%{supplying_station_id: id}), do: {:id, id}

  defp check_budget_change(%Scope{kind: :user}, _delta), do: :ok

  defp check_budget_change(_scope, delta) when delta <= 0,
    do: {:error, {:rule, "A Station can only add budget to a child item."}}

  defp check_budget_change(_scope, _delta), do: :ok
end
