defmodule Matara.Work.Evented.ApprovalRequest do
  @moduledoc false
  use Ecto.Schema

  alias Matara.Work.Ids

  @actions ~w(allow_once reject allow_for_work_item)

  @primary_key {:id, Ecto.UUID, autogenerate: false, read_after_writes: true}
  schema "work_item_approval_requests" do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid
    field :runner_session_id, Ecto.UUID
    field :request_id, Ecto.UUID
    field :attempt, :integer
    field :run, :integer
    field :tool_name, :string
    field :title, :string
    field :arguments_json, :string
    field :reason, :string
    field :offered_actions, {:array, :string}
    field :state, :string
    field :raised_at, :utc_datetime_usec
    field :closed_at, :utc_datetime_usec
    field :close_reason, :string
    field :action, :string
    field :answered_by_user_id, Ecto.UUID
    field :answered_at, :utc_datetime_usec
  end

  @fields ~w(id work_item_id work_order_id request_id attempt run tool_name title reason
             offered_actions state raised_at closed_at close_reason action answered_by_user_id
             answered_at)a

  def normalize_actions(actions) when is_list(actions) do
    normalized = Enum.filter(@actions, &(&1 in actions))

    if length(normalized) == length(actions) and length(normalized) >= 2 and
         "reject" in normalized,
       do: {:ok, normalized},
       else: invalid_actions()
  end

  def normalize_actions(_actions), do: invalid_actions()

  defp invalid_actions do
    Matara.Input.invalid_input(
      :offered_actions,
      "must contain reject and at least one of allow_once or allow_for_work_item, without duplicates or other actions"
    )
  end

  def project(request) do
    request
    |> Map.take(@fields)
    |> Map.put(:arguments, JSON.decode!(request.arguments_json))
  end
end
