defmodule Matara.Runtime.Policy do
  @moduledoc false
  @behaviour Bodyguard.Policy

  import Ecto.Query, only: [where: 3]
  import Matara.Access.Scope, only: [is_admin: 1]

  alias Matara.Access.Scope
  alias Matara.Repo
  alias Matara.Runtime.ApprovalRequest
  alias Matara.Runtime.Queries
  alias Matara.Work

  @runner_actions %{
    report_heartbeat: "report a heartbeat for it.",
    park: "park the Runner of it.",
    clear_parked: "clear the parked mark of it.",
    report_session: "report the state of its Run.",
    read_runner_view: "read the Runner's view of it.",
    read_wake: "read the wake of it.",
    read_extension: "read the extensions of it.",
    raise_approval_request: "raise an Approval Request on it.",
    read_approval_request: "read the Approval Requests of it.",
    close_approval_request: "close an Approval Request of it.",
    record_untranslatable_permission: "record an untranslatable permission on it.",
    read_approval_revision: "read the approval revision of it.",
    append_transcript: "append to the Transcript of it."
  }

  @runtime_actions [:report_heartbeats, :report_actual, :list_runs, :mint_runner_token]

  @impl true
  def authorize(action, %Scope{kind: :runtime}, _params) when action in @runtime_actions, do: true
  def authorize(:revoke_runner_token, scope, _params) when is_admin(scope), do: true
  def authorize(:list_approval_requests, %Scope{kind: :user}, _params), do: true
  def authorize(:list_waiting_approval_requests, %Scope{kind: :user}, _work_order), do: true

  def authorize(action, scope, item) when is_map_key(@runner_actions, action) do
    Work.worker?(item, scope) ||
      forbidden("Only the Runner of Work Item #{item.id} can #{@runner_actions[action]}")
  end

  def authorize(:read_transcript, %Scope{kind: :user}, _item), do: true

  def authorize(:read_transcript, _scope, item),
    do: forbidden("Only a user can read the Transcript of Work Item #{item.id}.")

  def authorize(action, %Scope{kind: :user} = scope, %ApprovalRequest{} = request)
      when action in [:get_approval_request, :answer_approval_request] do
    answerable?(scope, request) ||
      forbidden(
        "Only the customer of Work Order #{request.work_order_id} or an owner can " <>
          "answer Approval Request #{request.id}."
      )
  end

  def authorize(_action, _scope, _params), do: false

  defp answerable?(scope, %{id: id}),
    do: Repo.exists?(where(Queries.Approvals.answerable(scope), [request], request.id == ^id))

  defp forbidden(message), do: {:error, {:forbidden, message}}
end
