defmodule Matara.Work.Evented.RepositoryAccess do
  @moduledoc """
  Who may use the Repositories of an event-sourced Work Order. The Repositories
  themselves are kept by `Matara.Repositories`; `Matara.CrossContext` asks here
  first and then acts there.

  The supplier of an open Work Item, one in handoff, pushed back, in work or in
  review, creates a Repository of its Work Order. The state is read from the
  Work Item's view, so a creation at the instant the Work Item leaves those
  states acts on what it read. A caller who can see a Work Order lists its
  Repositories, and `Matara.Work.Policy` decides who fetches and who pushes.

  Each of these returns the Work Order as `Matara.Repositories` takes it: its
  `work_order_id` as text and its `floor_id`.

  `record_created/2` writes the History entry of a new Repository in the
  caller's transaction, and `notify/1` tells the History's subscribers after it
  commits.
  """

  import Ecto.Query

  alias Matara.Repo
  alias Matara.Work.{Evented, Ids, Policy, Views}
  alias Matara.Work.Evented.History

  @open_states ~w(in_handoff pushed_back in_work in_review)

  def authorize_creation(scope, work_item_id) do
    with {:ok, item} <- find_item(work_item_id),
         :ok <- Policy.authorize(scope, :create_repository, item),
         :ok <- check_open(item) do
      {:ok, %{work_order_id: to_string(item.work_order_id), floor_id: item.floor_id, item: item}}
    end
  end

  def authorize(scope, action, work_order_id)
      when action in [:list_repositories, :fetch_repository, :push_repository] do
    with :ok <- authorize_action(scope, action),
         {:ok, work_order} <- Evented.get_work_order(scope, work_order_id) do
      {:ok, %{work_order_id: to_string(work_order.id), floor_id: work_order.floor_id}}
    end
  end

  def record_created(%{item: item}, repository) do
    History.write(%{
      work_order_id: item.work_order_id,
      work_item_id: item.id,
      kind: "repository_created",
      actor: {:station, item.station_id},
      detail: %{
        repository_id: repository.id,
        name: repository.name,
        deliverable: repository.deliverable
      }
    })
  end

  def notify(%{work_order_id: work_order_id}), do: History.notify(work_order_id)

  defp authorize_action(_scope, :list_repositories), do: :ok
  defp authorize_action(scope, action), do: Policy.authorize(scope, action)

  defp find_item(work_item_id) do
    with {:ok, id} <- Ids.parse_work_item_id(work_item_id),
         %{} = item <-
           Repo.one(
             from item in Views.WorkItem,
               join: work_order in Views.WorkOrder,
               on: work_order.id == item.work_order_id,
               where: item.id == ^id,
               select: %{
                 id: item.id,
                 work_order_id: item.work_order_id,
                 station_id: item.station_id,
                 state: item.state,
                 floor_id: work_order.floor_id
               }
           ) do
      {:ok, item}
    else
      _ -> {:error, :not_found}
    end
  end

  defp check_open(%{state: state}) when state in @open_states, do: :ok

  defp check_open(item) do
    {:error,
     {:rule,
      "Work Item #{item.id} is #{item.state}. You can only create a Repository while it is " <>
        Enum.join(@open_states, " or ") <> "."}}
  end
end
