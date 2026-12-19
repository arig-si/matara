defmodule MataraWeb.Work.WorkOrderLive.Data.Read do
  @moduledoc false

  alias Matara.Work
  alias MataraWeb.Work.WorkOrderLive.Data.Gantt
  alias MataraWeb.Work.WorkOrderLive.Data.Outcome
  alias MataraWeb.Work.WorkOrderLive.Data.Request
  alias MataraWeb.Work.WorkOrderLive.Data.Source
  alias MataraWeb.Work.WorkOrderLive.Data.Summary
  alias MataraWeb.Work.WorkOrderLive.Data.WorkItem

  def read(scope, work_order_id, selected_work_item_id \\ nil) do
    work_order =
      scope |> Work.get_work_order!(work_order_id) |> Work.preload_work_order(full: true)

    source = Source.load(scope, work_order, selected_work_item_id)

    %{
      summary: Summary.build(source),
      outcome: Outcome.build(source),
      request: Request.build(source),
      gantt: Gantt.build(source),
      work_item: WorkItem.build(source)
    }
  end
end
