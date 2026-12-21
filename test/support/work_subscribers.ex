defmodule Matara.WorkSubscribers do
  @moduledoc false

  import Ecto.Query
  import ExUnit.Callbacks, only: [start_supervised!: 2]

  alias EventSourcing.Stream
  alias Matara.EventStore
  alias Matara.Repo
  alias Matara.Runtime.EventHandlers
  alias Matara.Work.Projections

  def start do
    start([
      Projections.Asks.projection(),
      Projections.Attachments.projection(),
      Projections.Blockers.projection(),
      Projections.Inbox.projection(),
      Projections.History.projection(),
      Projections.WorkOrders.projection(),
      EventHandlers.ApprovalClosing.event_handler(),
      EventHandlers.RaisedBlockers.event_handler(),
      EventHandlers.ClearedBlockers.event_handler()
    ])
  end

  def start(subscribers) do
    for subscriber <- subscribers do
      subscriber = %{
        subscriber
        | name: "#{subscriber.name}_#{System.unique_integer([:positive])}"
      }

      start_supervised!(
        EventStore.subscriber_spec(subscriber,
          callers: [self()],
          listen: false,
          poll_interval: :infinity
        ),
        id: subscriber.name
      )

      subscriber
    end
  end

  def settle(subscribers) do
    await(subscribers)
    await(subscribers)
  end

  defp await(subscribers) do
    streams =
      Repo.all(
        from stream in Stream,
          where: not like(stream.stream_name, "$all:%") and stream.stream_version > 0,
          select: {stream.stream_name, stream.stream_version}
      )

    for subscriber <- subscribers,
        {name, version} <- streams,
        do:
          true =
            EventStore.await_subscriber(subscriber, name, version) in [
              :ok,
              {:error, :event_not_found}
            ]

    :ok
  end
end
