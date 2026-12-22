defmodule Matara.Execution.AcpLinks do
  @moduledoc false

  alias Matara.Execution.AcpLink
  alias Matara.Execution.RetransmissionBuffer
  alias Matara.Repo

  def fetch(workbench_id), do: Repo.get(AcpLink, workbench_id)

  def insert(workbench_id, work_item_id) do
    Repo.insert!(
      %AcpLink{workbench_id: typeid(workbench_id), work_item_id: typeid(work_item_id)},
      on_conflict: :nothing
    )

    fetch(workbench_id)
  end

  def reset(workbench_id, %AcpLink{} = link) do
    {:ok, saved} =
      Repo.transact(fn ->
        RetransmissionBuffer.clear(workbench_id)
        {:ok, update!(link)}
      end)

    saved
  end

  def save(%AcpLink{} = link, lines, confirmed \\ 0) do
    {:ok, saved} =
      Repo.transact(fn ->
        saved = update!(link)
        RetransmissionBuffer.store(link.workbench_id, lines)
        if confirmed > 0, do: RetransmissionBuffer.confirm(link.workbench_id, confirmed)
        {:ok, saved}
      end)

    saved
  end

  defp update!(link) do
    link
    |> AcpLink.overwrite()
    |> Ecto.Changeset.force_change(:updated_at, DateTime.utc_now())
    |> Repo.update!()
  end

  defp typeid(%TypeID{} = id), do: id
  defp typeid(id) when is_binary(id), do: TypeID.from_string!(id)
end
