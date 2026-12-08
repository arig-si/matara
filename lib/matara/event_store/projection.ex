defmodule Matara.EventStore.Projection do
  @moduledoc """
  Describes a projection that runs in the background and follows one partition.
  `name` names it within its partition, `partition` is the partition's name,
  such as `"billing"`, `decode` turns a `RecordedEvent` into an event, as in
  `Matara.EventStore.Aggregate`, and `handle` is a function `(Ecto.Multi.t(),
  event) -> Ecto.Multi.t()` that adds the writes for one decoded event to the
  Multi, the same shape as `execute/4`'s `:projections`. Each event gets a
  Multi of its own, so step names need only be unique within one event.
  `after_commit`, which may be left out, is a function `(changes) -> any`. Once
  a batch has committed, it is called with the changes of each event's Multi,
  in order. It is how a projection tells others what it wrote. It is not called
  for a batch that was rolled back, nor when the process stops between the
  commit and the call.

  Start one under the application's supervision tree with
  `{Matara.EventStore.Projection, projection}`, or
  `{Matara.EventStore.Projection, {projection, opts}}`. The options are
  `:batch_size`, the most events handled in one transaction (100),
  `:poll_interval`, how often it looks for events in milliseconds when it hears
  no notification (5000) or `:infinity`, `:listen`, whether it wakes on the
  notification of an append (true), and `:callers`, the processes the projection runs on
  behalf of, put in its `$callers` as a `Task` has them, so that a test's SQL
  sandbox reaches it.

  It handles the partition's events in order. Each batch's writes and the
  projection's position commit in one transaction, which first moves the
  position from the value it read to the batch's last event and stops when the
  position had already moved. So an event is written once even when the
  projection crashes or restarts in the middle of a batch, or a second copy
  runs on another node. After a restart it continues after the last batch it
  committed. A batch that fails is rolled back, logged and retried with backoff.

  `await/4` returns once the projection has handled the event at
  `stream_version` of `stream_name`, the stream it was appended to.
  """

  alias Matara.EventStore.ProjectionServer

  @enforce_keys [:name, :partition, :decode, :handle]
  defstruct @enforce_keys ++ [after_commit: nil]

  def child_spec(%__MODULE__{} = projection), do: child_spec({projection, []})

  def child_spec({%__MODULE__{} = projection, opts}) do
    %{
      id: {__MODULE__, projection.partition, projection.name},
      start: {ProjectionServer, :start_link, [{projection, opts}]}
    }
  end

  defdelegate await(projection, stream_name, stream_version, timeout \\ 5_000),
    to: ProjectionServer
end
