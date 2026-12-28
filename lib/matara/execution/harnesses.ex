defmodule Matara.Execution.Harnesses do
  @moduledoc false

  import Ecto.Query

  alias Matara.EventStore
  alias Matara.Execution.Acp
  alias Matara.Execution.AcpLink
  alias Matara.Execution.Codec
  alias Matara.Execution.Events.SessionLost
  alias Matara.Execution.Harness
  alias Matara.Execution.Partition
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

  def record(harness_id, events, changes \\ [])

  def record(_harness_id, [], []), do: :ok

  def record(harness_id, events, changes) do
    {:ok, _changes} =
      Repo.transact(fn ->
        {1, [version]} =
          Repo.update_all(
            from(harness in Harness, where: harness.id == ^harness_id, select: harness.version),
            inc: [version: length(events)],
            set: [updated_at: DateTime.utc_now()] ++ changes
          )

        append(harness_id, version - length(events), events)
      end)

    :ok
  end

  def lose(%AcpLink{} = link, reason) do
    now = DateTime.utc_now()

    lost = %SessionLost{
      harness_id: link.harness_id,
      work_item_id: link.work_item_id,
      reason: reason,
      at: now
    }

    events = Acp.interruption(link, now) ++ [lost]
    :ok = record(link.harness_id, events, lost_at: now, prompt: nil)
    events
  end

  def publish(work_item_id, events),
    do: Enum.each(events, &WorkItemEvents.publish(work_item_id, &1))

  defp append(_harness_id, _version, []), do: {:ok, %{}}

  defp append(harness_id, version, events) do
    harness_id
    |> to_string()
    |> EventStore.append(version, Enum.map(events, &Codec.encode/1),
      partition: Partition.name(),
      stream_type: "harness"
    )
    |> Repo.transact()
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
