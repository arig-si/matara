defmodule Matara.Work.Evented.History do
  @moduledoc """
  The History of a Work Order: the entries people read as its timeline, kept in
  `Matara.Work.Views.WorkOrderHistoryEntry` and ordered by their `seq`.
  `Matara.Work.Evented.HistoryProjection` writes the entries for the events of
  the `work` partition.

  `write/2` writes one entry in the caller's transaction. It takes the entry's
  `work_order_id`, `work_item_id`, `kind`, one of `kinds/0`, and `actor`,
  `{:user, id}`, `{:station, id}` or `:system`, and optionally `to_state`,
  `detail` and `at`, the time it happened, now when left out. The actor is kept
  with its name, and `from_state` is the `to_state` of the Work Item's latest
  entry that has one.

  An entry is written in a transaction, so the writer calls `notify/1` once it
  has committed; subscribers of `topic/1` are then told
  `{:work_order_history, work_order_id}`.
  """

  import Ecto.Query

  alias Matara.{Accounts, Repo, Revisions}
  alias Matara.Work.Views.WorkOrderHistoryEntry

  @kinds ~w(submitted created committed pushed_back amended returned accepted rejected
            cancelled paused resumed budget_changed profile_changed ask_asked ask_answered
            ask_closed held retried)

  def kinds, do: @kinds

  def write(repo \\ Repo, attrs) do
    true = attrs.kind in @kinds
    to_state = attrs[:to_state] && to_string(attrs.to_state)

    repo.insert!(%WorkOrderHistoryEntry{
      work_order_id: attrs.work_order_id,
      work_item_id: attrs.work_item_id,
      at: attrs[:at] || DateTime.utc_now(),
      kind: attrs.kind,
      actor: actor(repo, attrs.actor),
      from_state: to_state && from_state(repo, attrs.work_item_id),
      to_state: to_state,
      detail: attrs[:detail] || %{}
    })
  end

  def topic(work_order_id), do: "work_order_history:#{work_order_id}"

  def notify(work_order_id) do
    id = to_string(work_order_id)
    Phoenix.PubSub.broadcast(Matara.PubSub, topic(id), {:work_order_history, id})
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

  defp actor(_repo, {:user, id}),
    do: %{kind: "person", id: id, name: Accounts.get_user_email!(id)}

  defp actor(repo, {:station, id}) do
    name =
      repo.one(
        from station in Revisions.stations(), where: station.id == ^id, select: station.name
      )

    %{kind: "station", id: id, name: name}
  end

  defp actor(_repo, :system), do: %{kind: "system", id: nil, name: "Matara"}
end
