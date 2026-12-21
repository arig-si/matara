defmodule Matara.Execution.Conversations do
  @moduledoc false

  import Ecto.Query

  alias Matara.Execution.ConversationRecord
  alias Matara.Execution.StoredMessage
  alias Matara.Repo

  def fetch(workbench_id), do: Repo.get(ConversationRecord, workbench_id)

  def insert(workbench_id, work_item_id) do
    Repo.insert!(
      %ConversationRecord{
        workbench_id: typeid(workbench_id),
        work_item_id: typeid(work_item_id)
      },
      on_conflict: :nothing
    )

    fetch(workbench_id)
  end

  def reset(workbench_id, record) do
    Repo.transact(fn ->
      Repo.delete_all(from(m in StoredMessage, where: m.workbench_id == ^workbench_id))
      save(record, [])
    end)
  end

  def save(%ConversationRecord{} = record, lines) do
    Repo.transact(fn ->
      changes = record |> Map.take(ConversationRecord.columns()) |> Map.to_list()

      Repo.update_all(
        from(r in ConversationRecord, where: r.workbench_id == ^record.workbench_id),
        set: changes ++ [updated_at: DateTime.utc_now()]
      )

      if lines != [] do
        Repo.insert_all(
          StoredMessage,
          for(
            {seq, line} <- lines,
            do: %{workbench_id: record.workbench_id, seq: seq, line: line}
          )
        )
      end

      {:ok, :saved}
    end)
  end

  def messages_after(workbench_id, seq) do
    Repo.all(
      from m in StoredMessage,
        where: m.workbench_id == ^workbench_id and m.seq > ^seq,
        order_by: m.seq,
        select: {m.seq, m.line}
    )
  end

  def confirm(workbench_id, upto) do
    Repo.delete_all(
      from(m in StoredMessage, where: m.workbench_id == ^workbench_id and m.seq <= ^upto)
    )
  end

  def delete(workbench_id),
    do: Repo.delete_all(from(r in ConversationRecord, where: r.workbench_id == ^workbench_id))

  defp typeid(%TypeID{} = id), do: id
  defp typeid(id) when is_binary(id), do: TypeID.from_string!(id)
end
