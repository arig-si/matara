defmodule Matara.Work.UseCases.ApprovalSessions do
  import Matara.Input, only: [parse_input: 2]
  import Matara.Work.ApprovalClosing, only: [approval_closure_events: 1]
  import Matara.Work.Item, only: [is_supplier: 2]

  alias Matara.History
  alias Matara.Access.Scope
  alias Matara.Work.{ApprovalSession, Queries, Transaction}

  @session_fields [run: :integer, runner_session_id: :id]

  def get_approval_session(scope, item_id, params) do
    runner_command(scope, item_id, nil, :get_approval_session, fn _scope, order, item ->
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
      runner_command(scope, item_id, nil, :claim_approval_session, fn scope, order, item ->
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
      runner_command(scope, item_id, nil, :release_approval_session, fn scope, order, item ->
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
    with :ok <- authorize(scope, :approval_wake_revision),
         {:ok, item} <- Queries.Items.fetch_visible_item(scope, item_id),
         :ok <- authorize(scope, :approval_wake_revision, item) do
      {:ok, History.approval_revision(item.id)}
    end
  end

  defp close_waiting(order, item, value, reason) do
    {:ok, order, value, approval_closure_events(%{item.id => {item, reason}})}
  end

  defp runner_command(scope, item_id, kind, action, command) do
    with :ok <- authorize(scope, action) do
      Transaction.run_on_item(scope, item_id, kind, fn scope, order, item ->
        with :ok <- authorize(scope, action, item), do: command.(scope, order, item)
      end)
    end
  end

  defp unchanged(order, value), do: {:ok, order, value, []}

  defp authorize(%Scope{kind: :runner}, :get_approval_session), do: :ok
  defp authorize(%Scope{kind: :runner}, :claim_approval_session), do: :ok
  defp authorize(%Scope{kind: :runner}, :release_approval_session), do: :ok
  defp authorize(%Scope{kind: :runner}, :approval_wake_revision), do: :ok
  defp authorize(_scope, _action), do: {:error, :forbidden}

  defp authorize(scope, :get_approval_session, item) when is_supplier(scope, item), do: :ok
  defp authorize(scope, :claim_approval_session, item) when is_supplier(scope, item), do: :ok
  defp authorize(scope, :release_approval_session, item) when is_supplier(scope, item), do: :ok
  defp authorize(scope, :approval_wake_revision, item) when is_supplier(scope, item), do: :ok
  defp authorize(_scope, _action, _item), do: {:error, :forbidden}
end
