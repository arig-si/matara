defmodule MataraWeb.Rest.V1.OrderJSON do
  alias MataraWeb.Shared.Views.HistoryEntry
  alias MataraWeb.Shared.Views.WorkOrder

  def index(%{page: page}), do: %{page | data: Enum.map(page.data, &WorkOrder.show/1)}

  def show(%{work_order: work_order}), do: %{data: WorkOrder.show(work_order)}

  def detail(%{order: order}), do: %{data: WorkOrder.detail(order)}

  def history(%{page: page}), do: %{page | data: Enum.map(page.data, &HistoryEntry.show/1)}
end
