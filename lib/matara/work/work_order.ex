defmodule Matara.Work.WorkOrder do
  @moduledoc """
  The event-sourced Work Order. It is rebuilt from its events with
  `apply_event/2`. An action takes params that `Matara.Work.WorkOrder.Params`
  already validated, plus the ids and actor in `opts`, and returns
  `{:ok, events}` or, when it refuses, `{:error, {kind, message}}`. It reads no
  database and no clock.
  """

  alias Matara.Work.Events.{WorkItemCreated, WorkOrderCreated, WorkOrderSubmitted}

  defstruct [
    :id,
    :floor_id,
    :revision_id,
    :customer_id,
    :due_on,
    :submitted_by_user_id,
    :root_work_item_id,
    status: :new,
    work_items: %{}
  ]

  def submit_work_order(%__MODULE__{status: :new}, params, opts) do
    id = Keyword.fetch!(opts, :work_order_id)
    root_id = Keyword.fetch!(opts, :root_work_item_id)

    {:ok,
     [
       %WorkOrderCreated{
         work_order_id: id,
         floor_id: params.floor_id,
         revision_id: params.revision_id,
         customer_id: params.customer_id,
         due_on: params.due_on
       },
       %WorkOrderSubmitted{
         work_order_id: id,
         root_work_item_id: root_id,
         submitted_by_user_id: Keyword.fetch!(opts, :submitted_by_user_id)
       },
       %WorkItemCreated{
         work_item_id: root_id,
         work_order_id: id,
         station_id: params.station_id,
         title: params.title,
         request: params.request,
         acceptance: params.acceptance,
         profile: params.profile,
         budget_nano: params.budget_nano
       }
     ]}
  end

  def submit_work_order(%__MODULE__{}, _params, _opts),
    do: {:error, {:conflict, "the Work Order is not new"}}

  def apply_event(%__MODULE__{} = work_order, %WorkOrderCreated{} = event) do
    %{
      work_order
      | id: event.work_order_id,
        floor_id: event.floor_id,
        revision_id: event.revision_id,
        customer_id: event.customer_id,
        due_on: event.due_on,
        status: :created
    }
  end

  def apply_event(%__MODULE__{} = work_order, %WorkOrderSubmitted{} = event) do
    %{
      work_order
      | root_work_item_id: event.root_work_item_id,
        submitted_by_user_id: event.submitted_by_user_id,
        status: :submitted
    }
  end

  def apply_event(%__MODULE__{} = work_order, %WorkItemCreated{} = event) do
    item =
      event
      |> Map.take([:station_id, :title, :request, :acceptance, :profile, :budget_nano])
      |> Map.put(:id, event.work_item_id)

    put_in(work_order.work_items[event.work_item_id], item)
  end
end
