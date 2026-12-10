defmodule MataraWeb.Rest.V1.OrderJSON do
  alias MataraWeb.WorkJson

  def index(%{page: page}), do: %{page | data: Enum.map(page.data, &WorkJson.work_order/1)}

  def show(%{work_order: work_order}), do: %{data: WorkJson.work_order(work_order)}

  def detail(%{order: order}), do: %{data: WorkJson.work_order_detail(order)}

  def history(%{page: page}), do: %{page | data: Enum.map(page.data, &WorkJson.history_entry/1)}
end
