defmodule Matara.Work.History do
  import Ecto.Query
  import Phoenix.PubSub, only: [broadcast: 3]
  alias Matara.Accounts.User
  alias Matara.Revisions
  alias Matara.Repo
  alias Matara.Work.Event

  @orders_topic "work-orders"
  @asks_topic "work-asks"
  @ask_events ~w(ask_asked ask_answered ask_closed)
  @event_fields [:target_station_id, :from_state, :to_state, :attempt]
  @event_options [
    :actor,
    :refresh_wanted,
    :wanted_item_id,
    :explicit_act,
    :previous_wanted,
    :run_ended
  ]

  def subscribe_orders, do: Phoenix.PubSub.subscribe(Matara.PubSub, @orders_topic)

  def subscribe_asks, do: Phoenix.PubSub.subscribe(Matara.PubSub, @asks_topic)

  def unsubscribe(order_id), do: Phoenix.PubSub.unsubscribe(Matara.PubSub, topic(order_id))

  def append(_order, _principal, []), do: :ok

  def append(order, principal, events) do
    actor = actor(principal)
    at = DateTime.utc_now()

    rows =
      Enum.map(events, fn {kind, item, attrs} ->
        true = kind in Event.kinds()

        %{
          order_id: order.id,
          item_id: item.id,
          kind: kind,
          at: at,
          actor: if(attrs[:actor] == :system, do: actor(:system), else: actor),
          target_station_id: attrs[:target_station_id],
          from_state: attrs[:from_state],
          to_state: attrs[:to_state],
          attempt: Map.get(attrs, :attempt, item.attempt),
          detail: Map.drop(attrs, @event_fields ++ @event_options)
        }
      end)

    count = length(rows)

    {1, [last]} =
      from(counter in "history_counter", select: field(counter, :seq))
      |> Repo.update_all(inc: [seq: count])

    rows
    |> Enum.with_index(last - count + 1)
    |> Enum.map(fn {row, seq} -> Map.put(row, :seq, seq) end)
    |> Enum.chunk_every(1_000)
    |> Enum.each(&Repo.insert_all(Event, &1))
  end

  defp actor(:system), do: %{kind: "system", id: nil, name: "Matara"}

  defp actor(%{kind: :person, subject_id: id}),
    do: %{kind: "person", id: id, name: Repo.get!(User, id).email}

  defp actor(%{kind: :runner, station_id: id}),
    do: %{kind: "runner", id: id, name: Repo.get!(Revisions.stations(), id).name}

  defp actor(%{kind: :runtime}), do: %{kind: "runtime", id: nil, name: "Runtime"}

  def notify(order_id, events) do
    broadcast(Matara.PubSub, topic(order_id), {:history_changed, order_id})
    broadcast(Matara.PubSub, @orders_topic, :orders_changed)

    if Enum.any?(events, fn {kind, _item, _attrs} -> kind in @ask_events end) do
      broadcast(Matara.PubSub, @asks_topic, :asks_changed)
    end
  end

  def topic(order_id), do: "work-history:#{order_id}"
end
