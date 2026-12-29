defmodule Matara.Execution.Sessions do
  @moduledoc false

  import Ecto.Query

  alias Matara.Execution.Acp
  alias Matara.Execution.AcpLink
  alias Matara.Execution.Events
  alias Matara.Execution.Session
  alias Matara.Execution.SessionMessage
  alias Matara.Execution.WorkItemEvents
  alias Matara.Ids
  alias Matara.Repo

  @max_prompt_bytes 7_800_000

  def insert!(workbench_id, work_item_id) do
    %Session{}
    |> Session.changeset(%{
      id: Ids.new_session_id(),
      work_item_id: work_item_id,
      workbench_id: workbench_id
    })
    |> Repo.insert!()
  end

  def fetch(session_id), do: Repo.fetch(Session, session_id)

  def fetch(session_id, heard) do
    with {:ok, session} <- fetch(session_id) do
      unheard =
        from message in SessionMessage,
          where: message.number > ^heard and message.number <= ^session.version,
          order_by: message.number

      {:ok, Repo.preload(session, messages: unheard)}
    end
  end

  def subscribe(work_item_id), do: Phoenix.PubSub.subscribe(Matara.PubSub, topic(work_item_id))

  def start_session(session_id, instructions) do
    unstarted = from session in running(session_id), where: is_nil(session.instructions)

    case Repo.update_all(unstarted, set: [instructions: instructions]) do
      {1, [work_item_id]} -> tell(work_item_id, session_id)
      {0, []} -> check_running(session_id)
    end
  end

  def prompt(_session_id, _version, text) when byte_size(text) > @max_prompt_bytes,
    do: {:error, :too_large}

  def prompt(session_id, version, text) do
    unprompted =
      from session in running(session_id),
        where: session.version == ^version and is_nil(session.prompt)

    case Repo.update_all(unprompted, set: [prompt: text]) do
      {1, [work_item_id]} -> tell(work_item_id, session_id)
      {0, []} -> {:error, :stale}
    end
  end

  def record(session_id, happenings, changes \\ [])

  def record(_session_id, [], []), do: nil

  def record(session_id, happenings, changes) do
    now = DateTime.utc_now()

    {:ok, session} =
      Repo.transact(fn ->
        {1, [session]} =
          Repo.update_all(
            from(session in Session, where: session.id == ^session_id, select: session),
            inc: [version: length(happenings), runs: Session.runs(happenings)],
            set: happenings |> Session.after_happenings(now) |> Enum.concat(changes)
          )

        Repo.insert_all(SessionMessage, Session.messages(session, happenings, now))
        {:ok, session}
      end)

    session
  end

  def lose(%AcpLink{} = link, reason),
    do: record(link.session_id, Acp.interruption(link) ++ [{:lost, reason}], prompt: nil)

  def publish(nil), do: :ok

  def publish(%Session{} = session) do
    Events.publish(session)
    WorkItemEvents.publish(session.work_item_id, {:session_changed, session})
  end

  defp running(session_id) do
    from session in Session,
      where: session.id == ^session_id and is_nil(session.lost_at),
      select: session.work_item_id
  end

  defp check_running(session_id),
    do: if(Repo.exists?(running(session_id)), do: :ok, else: {:error, :lost})

  defp tell(work_item_id, session_id) do
    Phoenix.PubSub.broadcast(
      Matara.PubSub,
      topic(work_item_id),
      {:session_changed, to_string(session_id)}
    )
  end

  defp topic(work_item_id), do: "execution_session:#{work_item_id}"
end
