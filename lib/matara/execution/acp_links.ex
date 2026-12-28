defmodule Matara.Execution.AcpLinks do
  @moduledoc false

  alias Matara.Execution.Acp
  alias Matara.Execution.AcpLink
  alias Matara.Execution.Harnesses
  alias Matara.Execution.RetransmissionBuffer
  alias Matara.Repo

  def fetch(workbench_id), do: Repo.get(AcpLink, workbench_id)

  def insert(workbench_id, work_item_id) do
    {:ok, link} =
      Repo.transact(fn ->
        harness = Harnesses.insert!(workbench_id, work_item_id)

        {:ok,
         Repo.insert!(%AcpLink{
           workbench_id: harness.workbench_id,
           work_item_id: harness.work_item_id,
           harness_id: harness.id
         })}
      end)

    link
  end

  def reset(%AcpLink{} = link, stops) do
    interruption = Acp.interruption(link, DateTime.utc_now())

    {:ok, saved} =
      Repo.transact(fn ->
        RetransmissionBuffer.clear(link.workbench_id)
        :ok = Harnesses.record(link.harness_id, interruption, prompt: nil)
        {:ok, update!(Acp.restarted(link, stops))}
      end)

    Harnesses.publish(link.work_item_id, interruption)
    saved
  end

  def replace(%AcpLink{} = link) do
    {:ok, {saved, events}} =
      Repo.transact(fn ->
        RetransmissionBuffer.clear(link.workbench_id)
        events = Harnesses.lose(link, :not_resumed)
        harness = Harnesses.insert!(link.workbench_id, link.work_item_id)
        {:ok, {update!(Acp.replaced(link, harness.id)), events}}
      end)

    Harnesses.publish(link.work_item_id, events)
    saved
  end

  def save(%AcpLink{} = link, lines, confirmed \\ 0, events \\ [], changes \\ []) do
    {:ok, saved} =
      Repo.transact(fn ->
        saved = update!(link)
        RetransmissionBuffer.store(link.workbench_id, lines)
        if confirmed > 0, do: RetransmissionBuffer.confirm(link.workbench_id, confirmed)
        :ok = Harnesses.record(link.harness_id, events, changes)
        {:ok, saved}
      end)

    Harnesses.publish(link.work_item_id, events)
    saved
  end

  defp update!(link) do
    link
    |> AcpLink.overwrite()
    |> Ecto.Changeset.force_change(:updated_at, DateTime.utc_now())
    |> Repo.update!()
  end
end
