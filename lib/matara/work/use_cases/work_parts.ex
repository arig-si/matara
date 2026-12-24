defmodule Matara.Work.UseCases.WorkParts do
  @moduledoc false

  import Ecto.Query

  alias Matara.Repo
  alias Matara.Work.UseCases
  alias Matara.Work.Views
  alias Matara.Work.WorkOrder
  alias Matara.Work.WorkOrder.Params

  def upsert_work_parts(scope, work_item_id, attrs) do
    with {:ok, parts} <- Params.upsert_work_parts(attrs),
         {:ok, item} <- UseCases.WorkItems.authorize_item(scope, :upsert_work_parts, work_item_id) do
      params = %{work_item_id: item.id, parts: parts, at: DateTime.utc_now()}

      UseCases.WorkOrders.append(
        item.work_order_id,
        &WorkOrder.upsert_work_parts(&1, params),
        %{},
        []
      )
    end
  end

  def list_work_parts(scope, work_item_id) do
    with {:ok, item} <- UseCases.WorkItems.authorize_item(scope, :list_work_parts, work_item_id) do
      {:ok,
       Views.WorkPart
       |> where(work_item_id: ^item.id)
       |> order_by(:position)
       |> Repo.all()}
    end
  end
end
