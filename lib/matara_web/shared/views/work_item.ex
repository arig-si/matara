defmodule MataraWeb.Shared.Views.WorkItem do
  @moduledoc """
  The wire shapes of a Work Item, with a `wi_` id.
  """

  import MataraWeb.Shared.Views.Body
  import MataraWeb.Shared.Views.Id

  alias Matara.CrossContext.WorkItemStatus
  alias MataraWeb.Shared.Views.Attachment
  alias MataraWeb.Shared.Views.Blocker
  alias MataraWeb.Shared.Views.Runner

  def show(item, run \\ nil) do
    %{
      id: id(item.id),
      order_id: id(item.work_order_id),
      parent_id: id(item.parent_id),
      station_id: item.station_id,
      customer_station_id: item.customer_station_id,
      title: item.title,
      acceptance: body(item.acceptance_text),
      profile: item.profile,
      budget_nano: item.budget_nano,
      own_spend_nano: item.own_spend_nano,
      spent_nano: item.spent_nano,
      state: item.state,
      attempt: item.attempt,
      push_back_count: item.push_back_count,
      returned_attempt: item.returned_attempt,
      commitment: body(item.commitment_text),
      result: body(item.result_text),
      attachments: Attachment.of_item(item, "input", 1),
      returned_attachments: Attachment.of_item(item, "returned", item.returned_attempt),
      blockers: Blocker.of_item(item),
      run: run && Runner.of_item(run, item)
    }
  end

  def list_entry(%WorkItemStatus{item: item, run: run, approval_waiting: approval_waiting}) do
    item
    |> with_setup_output(run)
    |> Map.merge(%{
      created_at: item.created_at,
      state_changed_at: item.state_changed_at,
      approval_waiting: approval_waiting
    })
  end

  def detail(%WorkItemStatus{item: item, run: run, approval_waiting: approval_waiting}) do
    item
    |> with_setup_output(run)
    |> Map.merge(%{request: body(item.request_text), approval_waiting: approval_waiting})
  end

  def child(item) do
    %{
      id: id(item.id),
      parent_id: id(item.parent_id),
      station_id: item.station_id,
      title: item.title,
      state: item.state,
      budget_nano: item.budget_nano,
      spent_nano: item.spent_nano
    }
  end

  defp with_setup_output(item, run),
    do: Map.put(show(item, run), :setup_output, Runner.setup_output(item, run))
end
