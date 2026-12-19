defmodule Matara.Work.UseCases.Repositories do
  @moduledoc false

  alias Matara.Repo
  alias Matara.Work
  alias Matara.Work.History
  alias Matara.Work.Queries
  alias Matara.Work.UseCases

  @open_states ~w(in_handoff pushed_back in_work in_review)

  def authorize_repository_creation(scope, work_item_id) do
    with {:ok, item} <- Queries.WorkItems.fetch(work_item_id),
         :ok <- Bodyguard.permit(Work, :create_repository, scope, item),
         :ok <- check_open(item) do
      %{work_order: %{floor_id: floor_id}} = Repo.preload(item, :work_order)
      {:ok, %{work_order_id: to_string(item.work_order_id), floor_id: floor_id, item: item}}
    end
  end

  def authorize_repository_access(scope, action, work_order_id)
      when action in [:list_repositories, :fetch_repository, :push_repository] do
    with {:ok, work_order} <- UseCases.WorkOrders.fetch_work_order(scope, work_order_id),
         :ok <-
           if(action == :push_repository,
             do: Bodyguard.permit(Work, action, scope, work_order),
             else: :ok
           ) do
      {:ok, %{work_order_id: to_string(work_order.id), floor_id: work_order.floor_id}}
    end
  end

  def record_repository_created(%{item: item}, repository) do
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

  def notify_repository_created(%{work_order_id: work_order_id}),
    do: History.notify(work_order_id)

  defp check_open(%{state: state}) when state in @open_states, do: :ok

  defp check_open(item) do
    {:error,
     {:rule,
      "Work Item #{item.id} is #{item.state}. You can only create a Repository while it is " <>
        Enum.join(@open_states, " or ") <> "."}}
  end
end
