defmodule Matara.LlmWorkers.SessionListener do
  @moduledoc "Follows an LLM Worker while it works in its session."

  import Ecto.Query

  alias EventSourcing.EventHandler
  alias Matara.Access.Scope
  alias Matara.Execution
  alias Matara.Execution.Events.CostReported
  alias Matara.Execution.Events.SessionBusy
  alias Matara.Execution.Events.SessionClosed
  alias Matara.Execution.Events.SessionIdle
  alias Matara.Execution.Events.SessionOpened
  alias Matara.Execution.Events.TextWritten
  alias Matara.Ids
  alias Matara.LlmWorkers.LlmWorker
  alias Matara.LlmWorkers.NextStep
  alias Matara.LlmWorkers.RetryTurn
  alias Matara.LlmWorkers.Steps
  alias Matara.LlmWorkers.Timekeeping
  alias Matara.LlmWorkers.Turn
  alias Matara.LlmWorkers.WorkerScope
  alias Matara.Repo
  alias Matara.Work

  require Logger

  @retry_after_s 2
  @max_detail 2_000

  def handler do
    %EventHandler{
      name: "llm_workers",
      partition: Execution.partition_name(),
      decode: &{Execution.decode_event(&1), &1.stream_version},
      handle: &hear/1,
      max_failures: 10
    }
  end

  defp hear({event, version}) do
    case Repo.get_by(LlmWorker, session_id: event.session_id) do
      nil -> :ok
      %{session_version: heard} = llm_worker when version <= heard -> Steps.take(llm_worker)
      llm_worker -> follow(llm_worker, event, version)
    end
  end

  defp follow(llm_worker, event, version) do
    with :ok <- Timekeeping.record(llm_worker, event),
         :ok <- tell_work(llm_worker, event),
         {:ok, llm_worker} <- record(llm_worker, event, version),
         do: Steps.take(llm_worker)
  end

  defp tell_work(llm_worker, %CostReported{amount_nano: amount_nano, model: model}) do
    id = llm_worker.work_item_id
    attrs = %{amount_nano: amount_nano, model: model, estimate: false}

    case Work.report_spend(WorkerScope.scope(id), id, attrs) do
      {:ok, _work_order, _version} ->
        :ok

      {:error, {:rule, message}} ->
        Logger.warning("Work refused #{amount_nano} nano of spend on #{id}: #{message}")
        :ok

      error ->
        error
    end
  end

  defp tell_work(llm_worker, %SessionClosed{} = closed) do
    case failure(llm_worker, closed) do
      {nil, nil} -> :ok
      {reason, detail} -> raise_blocker(llm_worker, reason, detail)
    end
  end

  defp tell_work(_llm_worker, _event), do: :ok

  defp failure(llm_worker, %SessionClosed{failure_reason: nil}),
    do: {llm_worker.failure_reason, llm_worker.failure_detail}

  defp failure(_llm_worker, closed), do: {closed.failure_reason, closed.failure_detail}

  defp raise_blocker(%{work_item_id: work_item_id} = llm_worker, reason, detail) do
    scope = %{Scope.system() | principal: WorkerScope.principal(work_item_id)}

    attrs = %{
      id: to_string(Ids.blocker_id_of_session(llm_worker.session_id)),
      reason: reason,
      detail: String.slice(detail, 0, @max_detail)
    }

    case Work.raise_blocker(scope, work_item_id, attrs) do
      {:ok, work_order, version} -> Work.await_blockers(work_order.id, version)
      {:error, {:rule, _it_ended}} -> :ok
      error -> error
    end
  end

  defp record(llm_worker, event, version) do
    Repo.transact(fn ->
      changes = llm_worker |> changes(event) |> Map.put(:session_version, version)
      record_turn(llm_worker, event)

      if changes[:failed_turns] not in [nil, 0],
        do: retry_later(llm_worker, changes.failed_turns)

      llm_worker |> LlmWorker.changeset(changes) |> Repo.update()
    end)
  end

  defp changes(_llm_worker, %SessionOpened{restarted: restarted}),
    do: %{state: :stopped, opening: if(restarted, do: :restarted, else: :first), failed_turns: 0}

  defp changes(_llm_worker, %SessionBusy{prompted: true}), do: %{state: :in_turn, opening: nil}
  defp changes(_llm_worker, %SessionBusy{prompted: false}), do: %{state: :in_turn}

  defp changes(llm_worker, %SessionIdle{outcome: :done}) do
    if Repo.exists?(from turn in running_turn(llm_worker), where: turn.prompted),
      do: %{state: :stopped, failed_turns: 0},
      else: %{state: :stopped}
  end

  defp changes(_llm_worker, %SessionIdle{outcome: :interrupted}), do: %{state: :preparing}

  defp changes(llm_worker, %SessionIdle{outcome: :failed, error: error}) do
    case NextStep.after_failed_turn(llm_worker.failed_turns, error) do
      {:retry, failed_turns} ->
        %{state: :stopped, failed_turns: failed_turns}

      {:give_up, reason, detail} ->
        %{state: :stopped, failure_reason: reason, failure_detail: detail}
    end
  end

  defp changes(llm_worker, %SessionClosed{} = closed) do
    case failure(llm_worker, closed) do
      {nil, nil} -> %{state: :ended, ended_at: closed.at}
      _failure -> %{state: :blocked}
    end
  end

  defp changes(_llm_worker, _event), do: %{}

  defp record_turn(llm_worker, %SessionBusy{prompted: prompted, at: at}),
    do: Repo.insert!(%Turn{llm_worker_id: llm_worker.id, prompted: prompted, started_at: at})

  defp record_turn(llm_worker, %TextWritten{text: text}),
    do: update_running_turn(llm_worker, push: [commentary: text])

  defp record_turn(llm_worker, %SessionIdle{outcome: :done, text: text, at: at}),
    do:
      update_running_turn(llm_worker, set: [ended_at: at, outcome: :done, closing_message: text])

  defp record_turn(llm_worker, %SessionIdle{outcome: outcome, error: error, text: nil, at: at}),
    do: update_running_turn(llm_worker, set: [ended_at: at, outcome: outcome, error: error])

  defp record_turn(llm_worker, %SessionIdle{outcome: outcome, error: error, text: text, at: at}) do
    update_running_turn(llm_worker,
      set: [ended_at: at, outcome: outcome, error: error],
      push: [commentary: text]
    )
  end

  defp record_turn(_llm_worker, _event), do: :ok

  defp update_running_turn(llm_worker, changes),
    do: Repo.update_all(running_turn(llm_worker), changes)

  defp running_turn(llm_worker),
    do: from(turn in Turn, where: turn.llm_worker_id == ^llm_worker.id and is_nil(turn.ended_at))

  defp retry_later(llm_worker, failed_turns) do
    %{llm_worker_id: llm_worker.id, failed_turns: failed_turns}
    |> RetryTurn.new(schedule_in: @retry_after_s * failed_turns)
    |> Oban.insert!()
  end
end
