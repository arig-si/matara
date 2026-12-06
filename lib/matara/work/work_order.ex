defmodule Matara.Work.WorkOrder do
  @moduledoc """
  The event-sourced Work Order: a struct rebuilt from its events with
  `apply_event/2`, and actions that decide which events to add. Actions are
  pure; the caller supplies ids and whatever other contexts decided.
  """

  alias Matara.Input
  alias Matara.Work.Events.{WorkItemCreated, WorkOrderCreated, WorkOrderSubmitted}

  defstruct [
    :id,
    :state,
    :floor_id,
    :revision_id,
    :customer_id,
    :due_on,
    :submitted_by_user_id,
    :root_work_item_id,
    work_items: %{}
  ]

  @submit_fields [
    title: {:nonempty_string, 1_000},
    request: {:nonempty_string, 100_000},
    acceptance: {:string, 100_000},
    budget_nano: :positive,
    customer_id: :id,
    due_on: :iso_date
  ]
  @optional_submit_fields [:acceptance, :customer_id, :due_on]

  @doc """
  Submits a new Work Order. `params` are the submitted fields with string keys:
  `title`, `request`, `budget_nano` and the optional `acceptance`,
  `customer_id` and `due_on`. `opts` carry the ids and the facts the caller
  resolved: `:work_order_id`, `:root_work_item_id`, `:floor_id`,
  `:revision_id`, `:station_id`, `:profile` and `:submitted_by_user_id`.
  """
  def submit_work_order(%__MODULE__{state: nil}, params, opts) do
    with {:ok, values} <- Input.parse_input(params, @submit_fields, @optional_submit_fields) do
      work_order_id = Keyword.fetch!(opts, :work_order_id)
      root_id = Keyword.fetch!(opts, :root_work_item_id)

      {:ok,
       [
         %WorkOrderCreated{
           work_order_id: work_order_id,
           floor_id: Keyword.fetch!(opts, :floor_id),
           revision_id: Keyword.fetch!(opts, :revision_id),
           customer_id: values[:customer_id],
           due_on: values[:due_on] && Date.from_iso8601!(values.due_on)
         },
         %WorkOrderSubmitted{
           work_order_id: work_order_id,
           submitted_by_user_id: Keyword.fetch!(opts, :submitted_by_user_id),
           root_work_item_id: root_id
         },
         %WorkItemCreated{
           work_order_id: work_order_id,
           work_item_id: root_id,
           parent_id: nil,
           station_id: Keyword.fetch!(opts, :station_id),
           title: values.title,
           request: values.request,
           acceptance: values[:acceptance],
           profile: Keyword.get(opts, :profile),
           budget_nano: values.budget_nano
         }
       ]}
    end
  end

  def submit_work_order(%__MODULE__{}, _params, _opts), do: {:error, :already_submitted}

  def apply_event(%__MODULE__{} = work_order, %WorkOrderCreated{} = event) do
    %{
      work_order
      | id: event.work_order_id,
        state: :created,
        floor_id: event.floor_id,
        revision_id: event.revision_id,
        customer_id: event.customer_id,
        due_on: event.due_on
    }
  end

  def apply_event(%__MODULE__{} = work_order, %WorkOrderSubmitted{} = event) do
    %{
      work_order
      | state: :submitted,
        submitted_by_user_id: event.submitted_by_user_id,
        root_work_item_id: event.root_work_item_id
    }
  end

  def apply_event(%__MODULE__{} = work_order, %WorkItemCreated{} = event) do
    item = %{
      id: event.work_item_id,
      parent_id: event.parent_id,
      station_id: event.station_id,
      title: event.title,
      profile: event.profile,
      budget_nano: event.budget_nano
    }

    %{work_order | work_items: Map.put(work_order.work_items, item.id, item)}
  end
end
