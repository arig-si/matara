defmodule MataraWeb.Work.WorkOrderLive.Data.Read do
  @moduledoc false

  alias Matara.Timesheets
  alias Matara.Work
  alias MataraWeb.Work.WorkOrderLive.Data.Outcome
  alias MataraWeb.Work.WorkOrderLive.Data.Request
  alias MataraWeb.Work.WorkOrderLive.Data.Source
  alias MataraWeb.Work.WorkOrderLive.Data.Summary
  alias MataraWeb.Work.WorkOrderLive.Data.WorkItem

  def read(scope, work_order_id, selected_work_item_id \\ nil) do
    work_order =
      Work.get_work_order!(scope, work_order_id)

    {:ok, timesheets} = Timesheets.list_timesheets(scope, work_order)

    source =
      scope
      |> Source.load(work_order, selected_work_item_id)
      |> Source.put_timesheets(Timesheets.preload(timesheets))

    %{
      summary: Summary.build(source),
      outcome: Outcome.build(source),
      request: Request.build(source),
      work_item: WorkItem.build(source)
    }
  end
end
