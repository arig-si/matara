defmodule Matara.LlmWorkers.Steps do
  @moduledoc "Takes the next step with an LLM Worker."

  alias Matara.Execution
  alias Matara.LlmWorkers.LlmWorker
  alias Matara.LlmWorkers.NextStep
  alias Matara.LlmWorkers.Preparation
  alias Matara.LlmWorkers.Prompts
  alias Matara.LlmWorkers.WorkerScope
  alias Matara.Repo
  alias Matara.Work

  def take(%LlmWorker{} = llm_worker) do
    scope = WorkerScope.scope(llm_worker.work_item_id)

    with {:ok, wake} <- Work.fetch_worker_wake(scope, llm_worker.work_item_id),
         do: llm_worker |> NextStep.next(wake) |> take(llm_worker)
  end

  def close(%LlmWorker{} = llm_worker) do
    case Execution.close_session(llm_worker.session_id) do
      :ok -> :ok
      {:error, :not_found} -> end_llm_worker(llm_worker)
    end
  end

  defp take(:wait, _llm_worker), do: :ok
  defp take(:open_session, llm_worker), do: Preparation.open_session(llm_worker)
  defp take(:prepare, llm_worker), do: Preparation.start_over(llm_worker)
  defp take(:end, llm_worker), do: end_llm_worker(llm_worker)

  defp take(:close, llm_worker), do: close(llm_worker)

  defp take({:prompt, what}, llm_worker) do
    with {:ok, text} <- prompt(what, llm_worker), do: say(llm_worker, text)
  end

  defp prompt(:restarted, _llm_worker), do: {:ok, Prompts.restarted()}
  defp prompt({:unread, unread}, _llm_worker), do: {:ok, Prompts.wake(unread)}

  defp prompt(:first, %{work_item_id: work_item_id}) do
    with {:ok, view} <- Work.fetch_worker_view(WorkerScope.scope(work_item_id), work_item_id),
         do: {:ok, Prompts.first_prompt(view)}
  end

  defp say(llm_worker, text) do
    case Execution.prompt_session(llm_worker.session_id, llm_worker.session_version, text) do
      :ok ->
        :ok

      {:error, :stale} ->
        :ok

      {:error, :too_large} ->
        llm_worker
        |> update!(
          failure_reason: "agent_failed",
          failure_detail: "A message to the agent was too large to send."
        )
        |> take()
    end
  end

  defp end_llm_worker(llm_worker) do
    update!(llm_worker, state: :ended, ended_at: DateTime.utc_now())
    :ok
  end

  defp update!(llm_worker, changes),
    do: llm_worker |> LlmWorker.changeset(Map.new(changes)) |> Repo.update!()
end
