defmodule Matara.Execution.Harnesses do
  @moduledoc false

  import Ecto.Query

  alias Matara.Execution.Acp
  alias Matara.Execution.AcpLink
  alias Matara.Execution.Events
  alias Matara.Execution.Harness
  alias Matara.Execution.SessionMessage
  alias Matara.Execution.WorkItemEvents
  alias Matara.Ids
  alias Matara.Repo

  @max_prompt_bytes 7_800_000

  def insert!(workbench_id, work_item_id) do
    %Harness{}
    |> Harness.changeset(%{
      id: Ids.new_harness_id(),
      work_item_id: work_item_id,
      workbench_id: workbench_id
    })
    |> Repo.insert!()
  end

  def fetch(harness_id), do: Repo.fetch(Harness, harness_id)

  def fetch(harness_id, heard) do
    with {:ok, harness} <- fetch(harness_id) do
      unheard =
        from message in SessionMessage,
          where: message.number > ^heard and message.number <= ^harness.version,
          order_by: message.number

      {:ok, Repo.preload(harness, messages: unheard)}
    end
  end

  def subscribe(work_item_id), do: Phoenix.PubSub.subscribe(Matara.PubSub, topic(work_item_id))

  def start_session(harness_id, instructions) do
    without_session = from harness in running(harness_id), where: is_nil(harness.instructions)

    case Repo.update_all(without_session, set: [instructions: instructions]) do
      {1, [work_item_id]} -> tell(work_item_id, harness_id)
      {0, []} -> check_running(harness_id)
    end
  end

  def prompt(_harness_id, _version, text) when byte_size(text) > @max_prompt_bytes,
    do: {:error, :too_large}

  def prompt(harness_id, version, text) do
    unprompted =
      from harness in running(harness_id),
        where: harness.version == ^version and is_nil(harness.prompt)

    case Repo.update_all(unprompted, set: [prompt: text]) do
      {1, [work_item_id]} -> tell(work_item_id, harness_id)
      {0, []} -> {:error, :stale}
    end
  end

  def record(harness_id, happenings, changes \\ [])

  def record(_harness_id, [], []), do: nil

  def record(harness_id, happenings, changes) do
    now = DateTime.utc_now()

    {:ok, harness} =
      Repo.transact(fn ->
        {1, [harness]} =
          Repo.update_all(
            from(harness in Harness, where: harness.id == ^harness_id, select: harness),
            inc: [version: length(happenings), runs: Harness.runs(happenings)],
            set: happenings |> Harness.after_happenings(now) |> Enum.concat(changes)
          )

        Repo.insert_all(SessionMessage, Harness.messages(harness, happenings, now))
        {:ok, harness}
      end)

    harness
  end

  def lose(%AcpLink{} = link, reason),
    do: record(link.harness_id, Acp.interruption(link) ++ [{:lost, reason}], prompt: nil)

  def publish(nil), do: :ok

  def publish(%Harness{} = harness) do
    Events.publish(harness)
    WorkItemEvents.publish(harness.work_item_id, {:harness_changed, harness})
  end

  defp running(harness_id) do
    from harness in Harness,
      where: harness.id == ^harness_id and is_nil(harness.lost_at),
      select: harness.work_item_id
  end

  defp check_running(harness_id),
    do: if(Repo.exists?(running(harness_id)), do: :ok, else: {:error, :lost})

  defp tell(work_item_id, harness_id) do
    Phoenix.PubSub.broadcast(
      Matara.PubSub,
      topic(work_item_id),
      {:harness_changed, to_string(harness_id)}
    )
  end

  defp topic(work_item_id), do: "execution_harness:#{work_item_id}"
end
