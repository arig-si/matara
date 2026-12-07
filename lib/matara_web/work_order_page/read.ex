defmodule MataraWeb.WorkOrderPage.Read do
  @moduledoc false

  alias MataraWeb.WorkOrderPage.{Slice, Source}

  def read(scope, work_order_id, selected_work_item_id \\ nil) do
    with {:ok, source} <- Source.load(scope, work_order_id, selected_work_item_id) do
      {:ok,
       %{
         summary: Slice.Summary.build(source),
         needs_you: Slice.NeedsYou.build(source),
         outcome: Slice.Outcome.build(source),
         request: Slice.Request.build(source),
         gantt: Slice.Gantt.build(source),
         work_item: Slice.WorkItem.build(source)
       }}
    end
  end
end
