defmodule Matara.Execution.Sessions do
  @moduledoc false

  import Ecto.Query

  alias Matara.EventStore
  alias Matara.Execution.Codec
  alias Matara.Execution.Events.SessionClosed
  alias Matara.Execution.Partition
  alias Matara.Execution.Session
  alias Matara.Execution.SessionEvents
  alias Matara.Execution.Workbenches
  alias Matara.Repo

  @max_prompt_bytes 7_800_000

  def open(attrs) do
    insert =
      %Session{}
      |> Session.changeset(attrs)
      |> Repo.insert(on_conflict: :nothing, conflict_target: :id)

    with {:ok, session} <- insert, do: SessionEvents.publish_change(session.id)
  end

  def prompt(_session_id, _version, text) when byte_size(text) > @max_prompt_bytes,
    do: {:error, :too_large}

  def prompt(session_id, version, text) do
    unanswered =
      from session in running(session_id),
        where: session.version == ^version and is_nil(session.prompt)

    case Repo.update_all(unanswered, set: [prompt: text]) do
      {1, _} -> SessionEvents.publish_change(session_id)
      {0, _} -> {:error, :stale}
    end
  end

  def close(session_id) do
    Repo.update_all(running(session_id), set: [close_requested_at: DateTime.utc_now()])

    if Repo.get(Session, session_id),
      do: SessionEvents.publish_change(session_id),
      else: {:error, :not_found}
  end

  defp running(session_id) do
    from session in Session,
      where:
        session.id == ^session_id and is_nil(session.close_requested_at) and
          is_nil(session.closed_at)
  end

  def fetch_open(session_id) do
    case Repo.one(
           from session in Session, where: session.id == ^session_id and is_nil(session.closed_at)
         ) do
      nil -> {:error, :not_found}
      session -> {:ok, session}
    end
  end

  def list_open_ids do
    Repo.all(from session in Session, where: is_nil(session.closed_at), select: session.id)
  end

  def record(session_id, events, changes \\ [])

  def record(_session_id, [], []), do: :ok

  def record(session_id, events, changes) do
    {:ok, _changes} =
      Repo.transact(fn ->
        {1, [version]} =
          Repo.update_all(
            from(session in Session, where: session.id == ^session_id, select: session.version),
            inc: [version: length(events)],
            set: [updated_at: DateTime.utc_now()] ++ changes
          )

        append(session_id, version - length(events), events)
      end)

    for event <- events, do: SessionEvents.publish(session_id, event)
    :ok
  end

  defp append(_session_id, _version, []), do: {:ok, %{}}

  defp append(session_id, version, events) do
    session_id
    |> to_string()
    |> EventStore.append(version, Enum.map(events, &Codec.encode/1),
      partition: Partition.name(),
      stream_type: "session"
    )
    |> Repo.transact()
  end

  def finish(session_id, failure, connection_manager) do
    now = DateTime.utc_now()
    {reason, detail} = reason_and_detail(failure)

    closed = %SessionClosed{
      session_id: session_id,
      failure_reason: reason,
      failure_detail: detail,
      at: now
    }

    {:ok, workbench} =
      Repo.transact(fn ->
        workbench = Workbenches.remove(session_id)

        record(session_id, [closed],
          prompt: nil,
          closed_at: now,
          failure_reason: reason,
          failure_detail: detail
        )

        {:ok, workbench}
      end)

    if workbench, do: Workbenches.tell_destroyed(workbench, connection_manager)
    workbench
  end

  defp reason_and_detail(nil), do: {nil, nil}
  defp reason_and_detail({:failure, reason, detail}), do: {reason, detail}
end
