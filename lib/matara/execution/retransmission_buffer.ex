defmodule Matara.Execution.RetransmissionBuffer do
  @moduledoc "The messages Matara sent to a Harness and the provider has not confirmed, kept to send again after a rejoin."

  import Ecto.Query

  alias Matara.Execution.RetransmissionBuffer.Message
  alias Matara.Repo

  def store(_workbench_id, []), do: :ok

  def store(workbench_id, lines) do
    Repo.insert_all(
      Message,
      for({seq, line} <- lines, do: %{workbench_id: workbench_id, seq: seq, line: line})
    )

    :ok
  end

  def confirm(workbench_id, upto) do
    Repo.delete_all(from(m in Message, where: m.workbench_id == ^workbench_id and m.seq <= ^upto))
  end

  def list(workbench_id, after_seq) do
    Repo.all(
      from m in Message,
        where: m.workbench_id == ^workbench_id and m.seq > ^after_seq,
        order_by: m.seq,
        select: {m.seq, m.line}
    )
  end

  def clear(workbench_id),
    do: Repo.delete_all(from(m in Message, where: m.workbench_id == ^workbench_id))
end
