defmodule Matara.Work.UseCases.RunnerTokens do
  alias Matara.{Input, Repo}
  alias Matara.Access.{AccessToken, Scope, Tokens}
  alias Matara.Work.{Actions, ApprovalClosing, Queries, Transaction}

  def mint_runner_token(scope, item_id, attrs) do
    Repo.transact(fn ->
      with :ok <- authorize(scope, :mint_runner_token),
           {:ok, item} <- Queries.Items.fetch_accessible_item(scope, item_id, :runtime),
           {:ok, _order} <- Transaction.lock(item.order_id),
           {:ok, item} <- Queries.Items.fetch_accessible_item(scope, item.id, :runtime),
           :ok <- Actions.require_open_state(item, "mint a runner token"),
           {:ok, %{run: run}} <- Input.parse_input(attrs, run: :positive) do
        Tokens.insert(%AccessToken{kind: :runner, subject_id: item.id, run: run})
      end
    end)
  end

  def revoke_runner_token(scope, %AccessToken{kind: :runner, id: token_id, subject_id: item_id}) do
    outermost? = not Repo.in_transaction?()

    result =
      if authorize(scope, :revoke_runner_token) == :ok do
        Transaction.run(scope, nil, fn ->
          with {:ok, item} <- Queries.Items.fetch_visible_item(scope, item_id),
               {:ok, order} <- Transaction.lock(item.order_id),
               {:ok, item} <- Queries.Items.fetch_visible_item(scope, item_id),
               {:ok, token} <- Tokens.delete(token_id) do
            {:ok, order, token, ApprovalClosing.retire_approval_token(item, token_id)}
          end
        end)
      else
        {:error, :not_found}
      end

    with {:ok, token} <- result do
      if outermost?, do: Tokens.notify_revoked(token.id)
      {:ok, token}
    end
  end

  defp authorize(%Scope{kind: :runtime}, :mint_runner_token), do: :ok
  defp authorize(%Scope{kind: :person, role: :owner}, :revoke_runner_token), do: :ok
  defp authorize(%Scope{kind: :person, role: :admin}, :revoke_runner_token), do: :ok
  defp authorize(_scope, _action), do: {:error, :forbidden}
end
