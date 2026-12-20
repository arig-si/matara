defmodule MataraWeb.Shared.Views.WorkOrder do
  @moduledoc """
  The wire shapes of a Work Order, with a `wo_` id.
  """

  import MataraWeb.Shared.Views.Body
  import MataraWeb.Shared.Views.Id

  alias MataraWeb.Shared.Views.Blocker

  def show(work_order) do
    root = work_order.root_work_item

    %{
      id: id(work_order.id),
      revision_id: work_order.revision_id,
      floor_id: work_order.floor_id,
      root_item_id: id(work_order.root_work_item_id),
      title: root.title,
      created_at: root.created_at,
      submitted_by: %{kind: "user", id: work_order.submitted_by_user_id},
      state: root.state,
      blocked: Blocker.of_item(root) != [],
      budget_nano: root.budget_nano,
      spent_nano: root.spent_nano,
      customer_id: work_order.customer_id,
      due_on: work_order.due_on
    }
  end

  def detail({work_order, approval_waiting}) do
    root = work_order.root_work_item

    work_order
    |> show()
    |> Map.merge(%{
      request: body(root.request_text),
      acceptance: body(root.acceptance_text),
      approval_waiting: approval_waiting
    })
  end
end
