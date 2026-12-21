defmodule Matara.Work.Projections.WorkOrders do
  @moduledoc false

  import Ecto.Query

  alias Ecto.Multi
  alias EventSourcing.Projection
  alias Matara.Work.Codec
  alias Matara.Work.Events.WorkOrderCreated
  alias Matara.Work.Events.WorkOrderSubmitted
  alias Matara.Work.History
  alias Matara.Work.Partition
  alias Matara.Work.Views.WorkOrder

  def projection do
    %Projection{
      name: "work_orders",
      partition: Partition.name(),
      decode: &Codec.decode/1,
      project: &project/2,
      after_commit: &after_commit/1
    }
  end

  defp project(multi, %WorkOrderCreated{} = event) do
    work_order = %WorkOrder{
      id: event.work_order_id,
      floor_id: event.floor_id,
      revision_id: event.revision_id,
      customer_id: event.customer_id,
      due_on: event.due_on,
      status: "created"
    }

    Multi.insert(multi, :work_order, work_order, on_conflict: :nothing, conflict_target: :id)
  end

  defp project(multi, %WorkOrderSubmitted{} = event) do
    multi
    |> Multi.update_all(
      :work_order,
      from(work_order in WorkOrder, where: work_order.id == ^event.work_order_id),
      set: [
        status: "submitted",
        submitted_by_user_id: event.submitted_by_user_id,
        root_work_item_id: event.root_work_item_id
      ]
    )
    |> Multi.put(:submitted, event.work_order_id)
  end

  defp project(multi, _event), do: multi

  defp after_commit(%{submitted: id}), do: History.notify(id)
  defp after_commit(_changes), do: :ok
end
