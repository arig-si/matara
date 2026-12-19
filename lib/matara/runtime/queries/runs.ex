defmodule Matara.Runtime.Queries.Runs do
  @moduledoc false

  import Ecto.Query

  alias Matara.Access.AccessToken
  alias Matara.Access.Scope
  alias Matara.Runtime.RunnerPrincipal
  alias Matara.Runtime.Views.CurrentRun
  alias Matara.Work

  def unsettled_ids do
    from run in CurrentRun,
      where: is_nil(run.state) or fragment("?->>'value' != 'stopped'", run.state),
      select: run.id
  end

  def current_runs(work_item_ids), do: from(run in CurrentRun, where: run.id in ^work_item_ids)

  def authenticate_runner_token(%AccessToken{} = token) do
    with {:ok, runner} <- RunnerPrincipal.from_principal(token.principal),
         {:ok, item} <- Work.find_work_item(runner.item_id),
         :ok <- check_lifetime(item) do
      {:ok, runner_scope(token, runner)}
    end
  end

  def refresh_runner_scope(%Scope{kind: :runner, subject_id: subject_id}, token) do
    case authenticate_runner_token(token) do
      {:ok, %Scope{subject_id: ^subject_id} = scope} -> {:ok, scope}
      {:ok, %Scope{}} -> {:error, :principal_mismatch}
      error -> error
    end
  end

  def refresh_runner_scope(%Scope{}, _token), do: {:error, :principal_mismatch}

  defp check_lifetime(item) do
    if within_lifetime?(item), do: :ok, else: {:error, :work_item_ended}
  end

  defp within_lifetime?(item) do
    case Map.values(Work.ended_work_items([item.id])) do
      [] -> true
      [nil] -> false
      [at] -> DateTime.before?(DateTime.utc_now(), DateTime.shift(at, hour: 1))
    end
  end

  defp runner_scope(token, runner) do
    %Scope{
      kind: :runner,
      subject_id: to_string(runner.item_id),
      token_id: token.id,
      principal: token.principal
    }
  end
end
