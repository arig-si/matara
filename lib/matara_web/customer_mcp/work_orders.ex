defmodule MataraWeb.CustomerMcp.WorkOrders do
  @moduledoc false

  import MataraWeb.OpenApiRender, only: [render: 2]

  alias Matara.CrossContext
  alias Matara.OpenApiSchema.WorkOrderResponse
  alias Matara.Work

  def get(scope, id) do
    with {:ok, scope} <- refresh_scope(scope), do: read(scope, id)
  end

  def submit(scope, params) do
    with {:ok, scope} <- refresh_scope(scope),
         {:ok, submitted, version} <- Work.submit_work_order(scope, attrs(params)),
         :ok <- Work.await_work_orders(submitted.id, version),
         :ok <- Work.await_work_items(submitted.id, version),
         do: read(scope, submitted.id)
  end

  def act(scope, action, %{work_order_id: id} = params) do
    with {:ok, scope} <- refresh_scope(scope),
         {:ok, work_order} <- fetch(scope, id, preload_only: []),
         root_work_item_id = to_string(work_order.root_work_item_id),
         attrs = attrs(Map.delete(params, :work_order_id)),
         {:ok, _work_item} <- CrossContext.act_on_item(scope, root_work_item_id, action, attrs),
         do: read(scope, id)
  end

  defp read(scope, id) do
    with {:ok, work_order} <- fetch(scope, id),
         do: {:ok, render(work_order, WorkOrderResponse)}
  end

  defp refresh_scope(scope) do
    with {:error, _reason} <- CrossContext.refresh_scope(scope), do: {:error, :unauthenticated}
  end

  defp fetch(scope, id, opts \\ []) do
    {:ok, Work.get_work_order!(scope, id, opts)}
  rescue
    Ecto.NoResultsError -> {:error, :not_found}
  end

  defp attrs(%{} = params) when not is_struct(params) do
    for {key, value} <- params, not is_nil(value), into: %{}, do: {to_string(key), attrs(value)}
  end

  defp attrs(values) when is_list(values), do: Enum.map(values, &attrs/1)
  defp attrs(value), do: value
end
