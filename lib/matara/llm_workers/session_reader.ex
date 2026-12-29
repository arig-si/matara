defmodule Matara.LlmWorkers.SessionReader do
  @moduledoc "Reads from Execution where the session of an LLM Worker stands and what it wrote since the last read, keeps its Turns and tells Work when the Worker started and when it is gone."

  import Ecto.Query

  alias Matara.Access.Scope
  alias Matara.Execution
  alias Matara.LlmWorkers.InTurnMessage
  alias Matara.LlmWorkers.LlmWorker
  alias Matara.LlmWorkers.Steps
  alias Matara.LlmWorkers.Timekeeping
  alias Matara.LlmWorkers.Turn
  alias Matara.Repo
  alias Matara.Work

  def unfinished do
    from(llm_worker in LlmWorker,
      where: is_nil(llm_worker.ended_at),
      select: llm_worker.session_id
    )
    |> Repo.all()
    |> Enum.map(&to_string/1)
    |> Enum.concat(Work.list_worker_references(Scope.system()))
    |> Enum.uniq()
  end

  def catch_up(session_id) do
    llm_worker = Repo.get_by(LlmWorker, session_id: session_id)
    heard = if llm_worker, do: llm_worker.heard, else: 0

    case Execution.fetch_session(Scope.system(), session_id, heard) do
      {:ok, session} -> catch_up(llm_worker, session)
      {:error, :not_found} -> :ok
    end
  end

  defp catch_up(nil, %{started_at: nil, state: :lost} = session), do: tell_gone(session)
  defp catch_up(nil, %{started_at: nil}), do: :ok

  defp catch_up(nil, session) do
    with :ok <- tell_started(session),
         {:ok, llm_worker} <- create_llm_worker(session),
         do: catch_up(llm_worker, session)
  end

  defp catch_up(%{heard: heard} = llm_worker, %{version: heard}), do: Steps.take(llm_worker)

  defp catch_up(llm_worker, session) do
    with :ok <- if(session.state == :lost, do: tell_gone(session), else: :ok),
         {:ok, {llm_worker, times}} <- record(llm_worker, session),
         :ok <- Timekeeping.record(llm_worker, times),
         do: Steps.take(llm_worker)
  end

  defp create_llm_worker(session) do
    with {:ok, work_item} <- Work.fetch_work_item(session.work_item_id) do
      Repo.insert(%LlmWorker{
        work_item_id: work_item.id,
        work_order_id: work_item.work_order_id,
        session_id: session.id,
        heard: 0,
        started_at: session.started_at
      })
    end
  end

  defp record(llm_worker, session) do
    Repo.transact(fn ->
      unheard =
        from l in LlmWorker,
          where: l.id == ^llm_worker.id and l.heard == ^llm_worker.heard,
          select: l

      case Repo.update_all(unheard, set: [heard: session.version, ended_at: session.lost_at]) do
        {1, [llm_worker]} -> {:ok, {llm_worker, record_turns(llm_worker, session)}}
        {0, []} -> {:error, :stale}
      end
    end)
  end

  defp record_turns(llm_worker, session) do
    texts = Enum.group_by(session.messages, & &1.run)

    llm_worker
    |> running_turns()
    |> Enum.concat(Map.keys(texts))
    |> Enum.concat(if session.runs > 0, do: [session.runs], else: [])
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.flat_map(&record_turn(llm_worker, session, &1, Map.get(texts, &1, [])))
  end

  defp running_turns(llm_worker) do
    Repo.all(
      from turn in Turn,
        where: turn.llm_worker_id == ^llm_worker.id and is_nil(turn.ended_at),
        select: turn.number
    )
  end

  defp record_turn(llm_worker, session, number, texts) do
    {turn, started} = find_or_start_turn(llm_worker, session, number, texts)
    ending = if turn.ended_at, do: nil, else: ending(session, number)
    {closing, in_turn} = Enum.split_with(texts, &closing?(&1, ending))

    for %{text: text, written_at: at} <- in_turn,
        do: Repo.insert!(%InTurnMessage{turn_id: turn.id, text: text, written_at: at})

    started ++ end_turn(turn, ending, closing)
  end

  defp find_or_start_turn(llm_worker, session, number, texts) do
    if turn = Repo.get_by(Turn, llm_worker_id: llm_worker.id, number: number) do
      {turn, []}
    else
      at = started_at(session, number, texts)
      turn = Repo.insert!(%Turn{llm_worker_id: llm_worker.id, number: number, started_at: at})
      {turn, [started: at]}
    end
  end

  defp started_at(%{runs: number, running_at: at}, number, _texts), do: at
  defp started_at(_session, _overtaken, [%{written_at: at} | _texts]), do: at

  defp ending(%{runs: number, outcome: nil}, number), do: nil

  defp ending(%{runs: number} = session, number),
    do: %{outcome: session.outcome, error: session.error, ended_at: session.idle_at}

  defp ending(session, _overtaken), do: %{outcome: nil, ended_at: session.running_at}

  defp closing?(%{final: true}, %{outcome: outcome}) when outcome in [:done, nil], do: true
  defp closing?(_text, _ending), do: false

  defp end_turn(_turn, nil, []), do: []

  defp end_turn(turn, ending, closing) do
    closing_message = Enum.find_value(closing, & &1.text)

    turn
    |> Ecto.Changeset.change(Map.put(ending, :closing_message, closing_message))
    |> Repo.update!()

    [ended: ending.ended_at]
  end

  defp tell_started(session) do
    case Work.report_worker_started(Scope.system(), session.work_item_id, to_string(session.id)) do
      {:ok, _work_order, _version} -> :ok
      {:error, {:rule, _no_longer_its_worker}} -> :ok
      error -> error
    end
  end

  defp tell_gone(session) do
    with {:ok, _work_order, _version} <-
           Work.report_worker_gone(
             Scope.system(),
             session.work_item_id,
             to_string(session.id),
             gone_because(session.lost_because)
           ),
         do: :ok
  end

  defp gone_because(:not_resumed), do: "It stopped and could not go on where it was."
  defp gone_because(:workbench_gone), do: "Its place of work is gone."
end
