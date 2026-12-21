defmodule Matara.Execution.WorkerScope do
  @moduledoc "Who Execution is when it acts on a Work Item as its Worker."

  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Runtime.RunnerPrincipal
  alias Matara.Work

  def principal(work_item_id),
    do: RunnerPrincipal.to_principal(%RunnerPrincipal{item_id: work_item_id})

  def scope(work_item_id),
    do: %Scope{
      kind: :runner,
      subject_id: to_string(work_item_id),
      principal: principal(work_item_id)
    }

  def assign(work_item_id) do
    {:ok, worker} = Principal.dump(principal(work_item_id))

    retrying(fn ->
      with {:ok, _order, _version} <-
             Work.assign_worker(%Scope{kind: :runtime}, to_string(work_item_id), worker),
           do: :ok
    end)
  end

  def raise_blocker(work_item_id, reason, detail) do
    scope = %{Scope.system() | principal: principal(work_item_id)}

    retrying(fn ->
      with {:ok, _order, _version} <-
             Work.raise_blocker(scope, to_string(work_item_id), %{
               reason: reason,
               detail: String.slice(detail, 0, 2_000)
             }),
           do: :ok
    end)
  end

  def report_spend(work_item_id, amount_nano, model) do
    with {:ok, _order, _version} <-
           Work.report_spend(scope(work_item_id), to_string(work_item_id), %{
             amount_nano: amount_nano,
             model: model,
             estimate: false
           }),
         do: :ok
  end

  defp retrying(fun, attempts \\ 20) do
    case fun.() do
      {:error, :not_found} when attempts > 1 ->
        Process.sleep(250)
        retrying(fun, attempts - 1)

      result ->
        result
    end
  end
end
