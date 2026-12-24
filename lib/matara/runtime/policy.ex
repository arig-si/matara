defmodule Matara.Runtime.Policy do
  @moduledoc false
  @behaviour Bodyguard.Policy

  alias Matara.Access.Scope

  @impl true
  def authorize(:list_approval_requests, %Scope{kind: :user}, _params), do: true

  def authorize(:read_transcript, %Scope{kind: :user}, _item), do: true

  def authorize(:read_transcript, _scope, item),
    do: forbidden("Only a user can read the Transcript of Work Item #{item.id}.")

  def authorize(:answer_approval_request, %Scope{kind: :user} = scope, %{
        request: request,
        customer?: customer?
      }) do
    (scope.role == :owner or customer?) ||
      forbidden(
        "Only the customer of Work Order #{request.work_order_id} or an owner can " <>
          "answer Approval Request #{request.id}."
      )
  end

  def authorize(_action, _scope, _params), do: false

  defp forbidden(message), do: {:error, {:forbidden, message}}
end
