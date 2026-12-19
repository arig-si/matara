defmodule Matara.Runtime.Policy do
  @moduledoc false
  @behaviour Bodyguard.Policy

  import Matara.Access.Scope, only: [is_admin: 1]

  alias Matara.Access.Principal
  alias Matara.Access.Scope

  @runner_actions %{
    read_approval_revision: "read the approval revision of it."
  }

  @impl true
  def authorize(:revoke_runner_token, scope, _params) when is_admin(scope), do: true

  def authorize(:revoke_runner_token, _scope, _params),
    do: forbidden("Only an owner or an admin can revoke a Runner token.")

  def authorize(:list_approval_requests, %Scope{kind: :user}, _params), do: true
  def authorize(:list_waiting_approval_requests, %Scope{kind: :user}, _work_order), do: true

  def authorize(action, scope, item) when is_map_key(@runner_actions, action) do
    worker?(item, scope) ||
      forbidden("Only the Runner of Work Item #{item.id} can #{@runner_actions[action]}")
  end

  def authorize(:read_transcript, %Scope{kind: :user}, _item), do: true

  def authorize(:read_transcript, _scope, item),
    do: forbidden("Only a user can read the Transcript of Work Item #{item.id}.")

  def authorize(action, %Scope{kind: :user} = scope, %{request: request, customer?: customer?})
      when action in [:get_approval_request, :answer_approval_request] do
    (scope.role == :owner or customer?) ||
      forbidden(
        "Only the customer of Work Order #{request.work_order_id} or an owner can " <>
          "answer Approval Request #{request.id}."
      )
  end

  def authorize(_action, _scope, _params), do: false

  defp worker?(%{worker: worker}, scope) when is_binary(worker), do: worker == principal(scope)
  defp worker?(_item, _scope), do: false

  defp principal(%Scope{principal: %Principal{} = principal}) do
    {:ok, worker} = Principal.dump(principal)
    worker
  end

  defp principal(_scope), do: nil

  defp forbidden(message), do: {:error, {:forbidden, message}}
end
