defmodule Matara.Execution.AcpLinks do
  @moduledoc false

  alias Matara.Execution.Acp
  alias Matara.Execution.AcpLink
  alias Matara.Execution.RetransmissionBuffer
  alias Matara.Execution.Sessions
  alias Matara.Repo

  def fetch(workbench_id), do: Repo.get(AcpLink, workbench_id)

  def insert(workbench_id, work_item_id) do
    {:ok, link} =
      Repo.transact(fn ->
        session = Sessions.insert!(workbench_id, work_item_id)

        {:ok,
         Repo.insert!(%AcpLink{
           workbench_id: session.workbench_id,
           work_item_id: session.work_item_id,
           session_id: session.id
         })}
      end)

    link
  end

  def reset(%AcpLink{} = link, stops) do
    {:ok, {saved, session}} =
      Repo.transact(fn ->
        RetransmissionBuffer.clear(link.workbench_id)
        session = Sessions.record(link.session_id, Acp.interruption(link), prompt: nil)
        {:ok, {update!(Acp.restarted(link, stops)), session}}
      end)

    Sessions.publish(session)
    saved
  end

  def replace(%AcpLink{} = link) do
    {:ok, {saved, lost}} =
      Repo.transact(fn ->
        RetransmissionBuffer.clear(link.workbench_id)
        lost = Sessions.lose(link, :not_resumed)
        session = Sessions.insert!(link.workbench_id, link.work_item_id)
        {:ok, {update!(Acp.replaced(link, session.id)), lost}}
      end)

    Sessions.publish(lost)
    saved
  end

  def save(%AcpLink{} = link, lines, confirmed \\ 0, happenings \\ [], changes \\ []) do
    {:ok, {saved, session}} =
      Repo.transact(fn ->
        saved = update!(link)
        RetransmissionBuffer.store(link.workbench_id, lines)
        if confirmed > 0, do: RetransmissionBuffer.confirm(link.workbench_id, confirmed)
        {:ok, {saved, Sessions.record(link.session_id, happenings, changes)}}
      end)

    Sessions.publish(session)
    saved
  end

  defp update!(link) do
    link
    |> AcpLink.overwrite()
    |> Ecto.Changeset.force_change(:updated_at, DateTime.utc_now())
    |> Repo.update!()
  end
end
