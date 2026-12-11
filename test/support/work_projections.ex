defmodule Matara.WorkProjections do
  @moduledoc """
  Runs the Work background projections for one test, which the application
  does not start under the SQL sandbox. `start/0` starts each under the test,
  and `settle/1` returns once they have handled every event appended so far.
  They neither poll nor wake on the appends of other tests: they read only
  when `settle/1` asks, so they do not queue on the test's connection.
  """

  import Ecto.Query
  import ExUnit.Callbacks, only: [start_supervised!: 2]

  alias Matara.EventStore
  alias Matara.EventStore.Stream
  alias Matara.EventStore.Subscriber
  alias Matara.Repo
  alias Matara.Work.Projections

  @modules [
    Projections.Inbox,
    Projections.Wanted,
    Projections.History,
    Matara.Runtime.Subscribers.ApprovalClosing,
    Matara.Runtime.Subscribers.RaisedBlockers,
    Matara.Runtime.Subscribers.ClearedBlockers
  ]

  def start(modules \\ @modules) do
    for module <- modules do
      projection = subscriber(module)

      projection = %{
        projection
        | name: "#{projection.name}_#{System.unique_integer([:positive])}"
      }

      start_supervised!(
        {Subscriber, {projection, callers: [self()], listen: false, poll_interval: :infinity}},
        id: projection.name
      )

      projection
    end
  end

  defp subscriber(module) do
    Code.ensure_loaded!(module)

    if function_exported?(module, :subscriber, 0),
      do: module.subscriber(),
      else: module.projection()
  end

  def settle(projections) do
    await(projections)
    await(projections)
  end

  defp await(projections) do
    streams =
      Repo.all(
        from stream in Stream,
          where: not like(stream.stream_name, "$all:%") and stream.stream_version > 0,
          select: {stream.stream_name, stream.stream_version}
      )

    for projection <- projections,
        {name, version} <- streams,
        do:
          true =
            EventStore.await_subscriber(projection, name, version) in [
              :ok,
              {:error, :event_not_found}
            ]

    :ok
  end
end
