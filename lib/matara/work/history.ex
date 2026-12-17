defmodule Matara.Work.History do
  @moduledoc false

  import Ecto.Query

  alias Matara.Accounts
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Work.Views.WorkOrderHistoryEntry

  @kinds ~w(submitted created committed pushed_back amended returned accepted rejected
            cancelled paused resumed budget_changed ask_asked ask_answered
            ask_closed blocker_raised blocker_cleared repository_created)

  def kinds, do: @kinds

  def write(repo \\ Repo, attrs) do
    true = attrs.kind in @kinds
    to_state = attrs[:to_state] && to_string(attrs.to_state)

    entry = %WorkOrderHistoryEntry{
      work_order_id: attrs.work_order_id,
      work_item_id: attrs.work_item_id,
      at: attrs[:at] || DateTime.utc_now(),
      kind: attrs.kind,
      actor: actor(repo, attrs.actor),
      from_state: to_state && from_state(repo, attrs.work_item_id),
      to_state: to_state,
      detail: attrs[:detail] || %{}
    }

    repo.insert!(struct!(entry, attrs[:text_ids] || %{}))
  end

  def topic(work_order_id), do: "work_order_history:#{work_order_id}"

  def work_orders_topic, do: "work_orders"

  def notify(work_order_id) do
    id = to_string(work_order_id)
    Phoenix.PubSub.broadcast(Matara.PubSub, topic(id), {:work_order_history, id})
    Phoenix.PubSub.broadcast(Matara.PubSub, work_orders_topic(), :work_orders_changed)
  end

  defp from_state(repo, work_item_id) do
    repo.one(
      from entry in WorkOrderHistoryEntry,
        where: entry.work_item_id == ^work_item_id and not is_nil(entry.to_state),
        order_by: [desc: entry.seq],
        limit: 1,
        select: entry.to_state
    )
  end

  defp actor(_repo, {:user, id}), do: %{kind: "user", id: id, name: Accounts.get_user_email!(id)}

  defp actor(repo, {:station, id}) do
    name =
      repo.one(
        from station in Revisions.stations(), where: station.id == ^id, select: station.name
      )

    %{kind: "station", id: id, name: name}
  end

  defp actor(_repo, :system), do: %{kind: "system", id: nil, name: "Matara"}
end
