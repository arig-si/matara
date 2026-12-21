defmodule Matara.Execution.Conversations do
  @moduledoc false

  import Ecto.Query

  alias Matara.Execution.ConversationRecord
  alias Matara.Repo

  @table "execution_messages"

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

  def reset(workbench_id, changes) do
    Repo.transact(fn ->
      Repo.delete_all(from(m in @table, where: m.workbench_id == ^dump(workbench_id)))
      save(workbench_id, changes)
      {:ok, :reset}
    end)
  end

  def save(workbench_id, changes) when changes == %{}, do: workbench_id
  def save(workbench_id, changes), do: save(workbench_id, changes, [])

  def save(workbench_id, changes, lines) do
    Repo.transact(fn ->
      Repo.update_all(
        from(r in ConversationRecord, where: r.workbench_id == ^workbench_id),
        set: Enum.to_list(changes) ++ [updated_at: DateTime.utc_now()]
      )

      if lines != [] do
        id = dump(workbench_id)

        Repo.insert_all(
          @table,
          for({seq, line} <- lines, do: %{workbench_id: id, seq: seq, line: line})
        )
      end

      {:ok, :saved}
    end)
  end

  def messages_after(workbench_id, seq) do
    Repo.all(
      from m in @table,
        where: m.workbench_id == ^dump(workbench_id) and m.seq > ^seq,
        order_by: m.seq,
        select: {m.seq, m.line}
    )
  end

  def confirm(workbench_id, upto) do
    Repo.delete_all(
      from(m in @table, where: m.workbench_id == ^dump(workbench_id) and m.seq <= ^upto)
    )
  end

  def delete(workbench_id) do
    Repo.delete_all(from(m in @table, where: m.workbench_id == ^dump(workbench_id)))
    Repo.delete_all(from(r in ConversationRecord, where: r.workbench_id == ^workbench_id))
  end

  defp dump(workbench_id), do: to_string(workbench_id)

  defp typeid(%TypeID{} = id), do: id
  defp typeid(id) when is_binary(id), do: TypeID.from_string!(id)
end
