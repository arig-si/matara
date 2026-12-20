defmodule MataraWeb.Shared.Views.Run do
  @moduledoc """
  The wire shapes of a Runtime Run: on its own, as the run of a Work Item for the Runtime API and as the run of a Work Item.
  """

  import MataraWeb.Shared.Views.Id

  alias Matara.Runtime

  def show(%{} = run) do
    %{
      work_item_id: id(run.id),
      run: run.run,
      heard: run.heard,
      parked_since: Runtime.parked_since(run),
      state: run.state,
      session: run.session,
      blocker: run.blocker,
      silences: run.not_responding_count
    }
  end

  def work_item(view) do
    view
    |> Map.drop([:work_order_id, :unread])
    |> Map.merge(%{
      work_item_id: id(view.work_item_id),
      order_id: id(view.work_order_id),
      pending: view.unread
    })
  end

  def for_item(item, run) do
    %{
      number: run.run,
      state: run.state,
      session: run.session,
      heard: run.heard,
      not_responding: not_responding(run, item),
      silences: run.not_responding_count,
      parked_since: Runtime.parked_since(run)
    }
  end

  def setup_output(%{state: state}, %{blocker: %{"reason" => "gave_up"}} = run)
      when state in ["in_handoff", "in_work"], do: Runtime.setup_output(run)

  def setup_output(_item, _run), do: nil

  defp not_responding(%{not_responding_count: count} = run, item) when count > 0 do
    heard_at = run.heard && run.heard["at"]
    %{since: heard_at || item.state_changed_at, run: run.run, heard_at: heard_at}
  end

  defp not_responding(_run, _item), do: nil
end
