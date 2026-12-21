defmodule Matara.Execution.ProviderReplies do
  @moduledoc "What each reply of a Workbench Provider, or its silence, means for an LLM Worker in each state, as a decision for the worker to apply."

  alias Matara.Execution.Blockers
  alias Matara.Execution.ProviderErrors

  @max_silences 3

  @type changes :: keyword()
  @type decision ::
          {:next, atom(), changes()}
          | {:retry, changes()}
          | {:ask_again, changes()}
          | {:retry_destroy, term()}
          | {:close, {:blocker, String.t(), String.t()}}
          | {:restart, :stop | :no_stop}
          | :begin_conversation
          | {:rejoin, non_neg_integer()}
          | :stopped
          | :destroyed
          | :replace
          | :ignore

  def reply(:creating, :create, :ok, %{relist?: true}), do: {:next, :listing, relist?: false}
  def reply(:creating, :create, :ok, _ctx), do: {:next, :awaiting_ready, []}

  def reply(:creating, :create, {:error, reason}, _ctx) do
    case ProviderErrors.classify(reason) do
      :connection -> {:retry, relist?: true}
      _answer -> {:close, Blockers.create_refused(reason)}
    end
  end

  def reply(:listing, :list, {:ok, listed}, %{workbench_id: workbench_id}),
    do: listed(Enum.find(listed, &(&1.id == workbench_id)))

  def reply(:listing, :list, {:error, reason}, ctx), do: problem(reason, ctx)

  def reply(:starting_agent, :start_agent, :ok, _ctx),
    do: {:next, :attaching, mode: :fresh, attempts: 0}

  def reply(:starting_agent, :start_agent, {:error, reason}, ctx), do: problem(reason, ctx)

  def reply(:attaching, :attach, {:ok, 0}, %{mode: :fresh}), do: :begin_conversation
  def reply(:attaching, :attach, {:ok, _history}, %{mode: :fresh}), do: {:restart, :stop}
  def reply(:attaching, :attach, {:ok, theirs}, %{mode: :rejoin}), do: {:rejoin, theirs}

  def reply(:attaching, :attach, {:error, reason}, ctx) do
    case ProviderErrors.classify(reason) do
      :unknown_agent -> {:restart, :no_stop}
      :gone -> {:restart, :stop}
      _other -> problem(reason, ctx)
    end
  end

  def reply(:stopping, :stop_agent, :ok, _ctx), do: :stopped
  def reply(:stopping, :stop_agent, {:error, reason}, ctx), do: problem(reason, ctx)

  def reply(:closing, :destroy, :ok, _ctx), do: :destroyed

  def reply(:closing, :destroy, {:error, reason}, _ctx) do
    case ProviderErrors.classify(reason) do
      {:fatal, :workbench_gone} -> :destroyed
      _other -> {:retry_destroy, reason}
    end
  end

  def reply(_state, _kind, _reply, _ctx), do: :ignore

  def silence(:destroy, _ctx), do: {:retry, []}

  def silence(:create, %{silences: silences}) when silences + 1 >= @max_silences,
    do: {:close, Blockers.create_unanswered()}

  def silence(:create, %{silences: silences}), do: {:retry, silences: silences + 1, relist?: true}
  def silence(_kind, _ctx), do: {:ask_again, []}

  defp listed(nil), do: :replace
  defp listed(%{state: :ready}), do: {:next, :preparing, []}
  defp listed(%{state: :creating}), do: {:next, :awaiting_ready, []}

  defp listed(%{state: :failed, message: message}),
    do: {:close, Blockers.workbench_failed(message)}

  defp problem(reason, ctx) do
    case ProviderErrors.classify(reason) do
      :connection -> {:retry, []}
      {:fatal, :workbench_gone} -> :replace
      {:fatal, failure} -> {:close, Blockers.from_failure(failure)}
      _answer -> refused(reason, ctx)
    end
  end

  defp refused(reason, %{attempts: attempts}) do
    case ProviderErrors.refusal(attempts) do
      :give_up -> {:close, Blockers.from_failure({:provider_refused, reason})}
      :retry -> {:retry, attempts: attempts + 1}
    end
  end
end
