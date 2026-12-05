defmodule Matara.Work.UseCases.ApprovalSessions do
  import Matara.Input, only: [parse_input: 2]
  import Matara.Work.Access, only: [item: 2]
  import Matara.Work.ApprovalClosing, only: [approval_closure_events: 1]

  alias Matara.History
  alias Matara.Work.{Access, ApprovalSession, Transaction}

  @session_fields [run: :integer, runner_session_id: :id]

  def get_approval_session(scope, item_id, params) do
    runner_command(scope, item_id, nil, fn _scope, order, item ->
      with {:ok, params} <- ApprovalSession.parse_query_run(params),
           {:ok, %{run: run}} <- parse_input(params, run: :integer),
           :ok <- ApprovalSession.open(order, item),
           :ok <- ApprovalSession.eligible_run(item, run, :claim) do
        unchanged(order, %{epoch: item.approval_epoch})
      end
    end)
  end

  def claim_approval_session(scope, item_id, attrs) do
    result =
      runner_command(scope, item_id, nil, fn scope, order, item ->
        with {:ok, %{run: run} = values} <-
               parse_input(attrs, @session_fields ++ [expected_epoch: :integer]),
             :ok <- ApprovalSession.open(order, item),
             :ok <- ApprovalSession.eligible_run(item, run, :claim) do
          case ApprovalSession.claim(scope, item, values) do
            {:claimed, receipt} -> close_waiting(order, item, receipt, "session_lost")
            {:existing, receipt} -> unchanged(order, receipt)
            {:fenced, error} -> unchanged(order, error)
            {:error, _} = error -> error
          end
        end
      end)

    case result do
      {:ok, {:error, _} = error} -> error
      result -> result
    end
  end

  def release_approval_session(scope, item_id, params) do
    result =
      runner_command(scope, item_id, nil, fn scope, order, item ->
        with {:ok, params} <- ApprovalSession.parse_query_run(params),
             {:ok, session} <- parse_input(params, @session_fields),
             :ok <- ApprovalSession.verify(scope, order, item, session) do
          ApprovalSession.advance(item)
          close_waiting(order, item, nil, "session_lost")
        end
      end)

    with {:ok, nil} <- result, do: :ok
  end

  def approval_wake_revision(scope, item_id) do
    with :ok <- require_kind(scope, :runner),
         {:ok, item} <- item(scope, item_id),
         :ok <- Access.supplier(scope, item) do
      {:ok, History.approval_revision(item.id)}
    end
  end

  defp close_waiting(order, item, value, reason) do
    {:ok, order, value, approval_closure_events(%{item.id => {item, reason}})}
  end

  defp require_kind(%{kind: kind}, kind), do: :ok
  defp require_kind(_scope, _kind), do: {:error, :forbidden}

  defp runner_command(scope, item_id, kind, command) do
    with :ok <- require_kind(scope, :runner) do
      Transaction.item(scope, item_id, kind, fn scope, order, item ->
        with :ok <- Access.supplier(scope, item), do: command.(scope, order, item)
      end)
    end
  end

  defp unchanged(order, value), do: {:ok, order, value, []}
end
