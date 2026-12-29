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
    {:ok, {saved, harness}} =
      Repo.transact(fn ->
        RetransmissionBuffer.clear(link.workbench_id)
        harness = Harnesses.record(link.harness_id, Acp.interruption(link), prompt: nil)
        {:ok, {update!(Acp.restarted(link, stops)), harness}}
      end)

    Harnesses.publish(harness)
    saved
  end

  def replace(%AcpLink{} = link) do
    {:ok, {saved, lost}} =
      Repo.transact(fn ->
        RetransmissionBuffer.clear(link.workbench_id)
        lost = Harnesses.lose(link, :not_resumed)
        harness = Harnesses.insert!(link.workbench_id, link.work_item_id)
        {:ok, {update!(Acp.replaced(link, harness.id)), lost}}
      end)

    Harnesses.publish(lost)
    saved
  end

  def save(%AcpLink{} = link, lines, confirmed \\ 0, happenings \\ [], changes \\ []) do
    {:ok, {saved, harness}} =
      Repo.transact(fn ->
        saved = update!(link)
        RetransmissionBuffer.store(link.workbench_id, lines)
        if confirmed > 0, do: RetransmissionBuffer.confirm(link.workbench_id, confirmed)
        {:ok, {saved, Harnesses.record(link.harness_id, happenings, changes)}}
      end)

    Harnesses.publish(harness)
    saved
  end

  defp update!(link) do
    link
    |> AcpLink.overwrite()
    |> Ecto.Changeset.force_change(:updated_at, DateTime.utc_now())
    |> Repo.update!()
  end
end
