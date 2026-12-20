defmodule Matara.Runtime.ApprovalRequest do
  @moduledoc false
  use ExOpenApiUtils

  import Matara.OpenApi

  alias Matara.Ids

  @actions ~w(allow_once reject allow_for_work_item)

  @primary_key {:id, Ecto.UUID, autogenerate: false, read_after_writes: true}
  schema "work_item_approval_requests" do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid
    field :station_id, Ecto.UUID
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

    field :arguments, :any, virtual: true
    field :station_name, :string, virtual: true
  end

  @action enum(@actions)

  open_api_property(key: :id, schema: uuid())
  open_api_property(key: :request_id, schema: uuid())
  open_api_property(key: :work_item_id, schema: id("wi"))
  open_api_property(key: :work_order_id, schema: id("wo"))
  open_api_property(key: :station_id, schema: uuid())

  open_api_property(
    key: :station_name,
    schema: %{required_text(64) | pattern: "^[a-z][a-z0-9-]*$"}
  )

  open_api_property(key: :attempt, schema: integer(1))
  open_api_property(key: :run, schema: counter(0))
  open_api_property(key: :tool_name, schema: %{text() | minLength: 1})
  open_api_property(key: :title, schema: %{text() | minLength: 1})

  open_api_property(
    key: :arguments,
    schema: %OpenApiSpex.Schema{
      nullable: true,
      description: "Any JSON value. Null indicates unavailable tool input."
    }
  )

  open_api_property(key: :reason, schema: nullable(text()))

  open_api_property(
    key: :offered_actions,
    schema: %{array(@action) | minItems: 1, maxItems: 3, uniqueItems: true}
  )

  open_api_property(key: :state, schema: enum(~w(waiting answered closed)))
  open_api_property(key: :raised_at, schema: timestamp())
  open_api_property(key: :action, schema: %{nullable(@action) | enum: [nil | @actions]})
  open_api_property(key: :answered_by_user_id, schema: nullable(uuid()))
  open_api_property(key: :answered_at, schema: nullable(timestamp()))
  open_api_property(key: :closed_at, schema: nullable(timestamp()))

  open_api_property(
    key: :close_reason,
    schema:
      nullable(enum([nil | ~w(order_ended item_ended run_ended session_lost callback_lost)]))
  )

  @runner_fields ~w(id request_id work_item_id work_order_id attempt run tool_name title arguments
                    reason offered_actions state raised_at action answered_by_user_id answered_at
                    closed_at close_reason)a

  open_api_schema(
    title: "ApprovalRequest",
    description: "A Runner's request that a person allows one tool call.",
    properties: @runner_fields ++ [:station_id, :station_name],
    required: @runner_fields ++ [:station_id, :station_name]
  )

  open_api_schema(
    title: "RunnerApprovalRequest",
    description: "An Approval Request as the Runner that raised it reads it.",
    properties: @runner_fields,
    required: @runner_fields
  )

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

  def project(request), do: %{request | arguments: JSON.decode!(request.arguments_json)}
end
