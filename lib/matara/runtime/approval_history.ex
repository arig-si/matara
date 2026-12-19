defmodule Matara.Runtime.ApprovalHistory do
  @moduledoc false

  import Ecto.Query

  alias Matara.Repo
  alias Matara.Runtime.Views.ApprovalHistoryEntry

  @kinds ~w(approval_request_raised approval_request_answered approval_request_closed
            approval_untranslatable)

  def kinds, do: @kinds

  def write(attrs) do
    true = attrs.kind in @kinds

    Repo.insert!(%ApprovalHistoryEntry{
      work_order_id: attrs.work_order_id,
      work_item_id: attrs.work_item_id,
      at: DateTime.utc_now(),
      kind: attrs.kind,
      actor: actor(attrs.actor),
      detail: attrs[:detail] || %{}
    })
  end

  def list(work_order_id),
    do: Repo.all(from entry in ApprovalHistoryEntry, where: entry.work_order_id == ^work_order_id)

  def entries do
    from entry in ApprovalHistoryEntry,
      select: %{
        seq: entry.seq,
        work_order_id: entry.work_order_id,
        work_item_id: entry.work_item_id,
        at: entry.at,
        kind: entry.kind,
        actor: entry.actor,
        from_state: type(^nil, :string),
        to_state: type(^nil, :string),
        detail: entry.detail
      }
  end

  def topic(work_order_id), do: "approval_history:#{work_order_id}"

  def work_orders_topic, do: "approval_work_orders"

  def notify(work_order_id) do
    id = to_string(work_order_id)
    Phoenix.PubSub.broadcast(Matara.PubSub, topic(id), {:work_order_history, id})
    Phoenix.PubSub.broadcast(Matara.PubSub, work_orders_topic(), :work_orders_changed)
  end

  def subscribe(work_order_id), do: Phoenix.PubSub.subscribe(Matara.PubSub, topic(work_order_id))

  def unsubscribe(work_order_id),
    do: Phoenix.PubSub.unsubscribe(Matara.PubSub, topic(work_order_id))

  def subscribe_work_orders, do: Phoenix.PubSub.subscribe(Matara.PubSub, work_orders_topic())

  defp actor({kind, id}), do: %{kind: to_string(kind), id: id}
  defp actor(:system), do: %{kind: "system", id: nil}
end
