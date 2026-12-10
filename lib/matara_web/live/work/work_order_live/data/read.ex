defmodule MataraWeb.Work.WorkOrderLive.Data.Read do
  @moduledoc false

  alias MataraWeb.Work.WorkOrderLive.Data.Gantt
  alias MataraWeb.Work.WorkOrderLive.Data.NeedsYou
  alias MataraWeb.Work.WorkOrderLive.Data.Outcome
  alias MataraWeb.Work.WorkOrderLive.Data.Request
  alias MataraWeb.Work.WorkOrderLive.Data.Source
  alias MataraWeb.Work.WorkOrderLive.Data.Summary
  alias MataraWeb.Work.WorkOrderLive.Data.WorkItem

  def read(scope, work_order_id, selected_work_item_id \\ nil) do
    with {:ok, source} <- Source.load(scope, work_order_id, selected_work_item_id) do
      {:ok,
       %{
         summary: Summary.build(source),
         needs_you: NeedsYou.build(source),
         outcome: Outcome.build(source),
         request: Request.build(source),
         gantt: Gantt.build(source),
         work_item: WorkItem.build(source)
       }}
    end
  end
end
