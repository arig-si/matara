defmodule Matara.Planning.WorkPart do
  @moduledoc false

  use Matara.Schema
  use Matara.OpenApi

  import Ecto.Changeset

  alias Matara.Planning.WorkPlan
  alias Matara.Text

  @ended_states [:done, :cancelled]
  @states [:planned, :started] ++ @ended_states

  schema "planning_work_parts" do
    field :position, :integer
    field :key, :string
    field :title, :string
    field :state, Ecto.Enum, values: @states, default: :planned
    field :depends_on, {:array, :string}, default: []
    field :started_at, :utc_datetime
    field :ended_at, :utc_datetime
    belongs_to :work_plan, WorkPlan

    timestamps(type: :utc_datetime)
  end

  open_api_property(key: :key, schema: required_text(64))
  open_api_property(key: :title, schema: required_text(1_000))
  open_api_property(key: :state, schema: enum(Enum.map(@states, &Atom.to_string/1)))
  open_api_property(key: :depends_on, schema: array(required_text(64)))

  @fields ~w(key title state depends_on)a

  open_api_schema(
    title: "WorkPart",
    description: "A step a Worker plans toward the result of its Work Item.",
    properties: @fields,
    required: @fields
  )

  def changeset(work_part, attrs, now) do
    work_part
    |> cast(attrs, @fields, empty_values: [])
    |> validate_required(@fields)
    |> Text.validate(:key, 64, :nonempty_string)
    |> Text.validate(:title, 1_000, :nonempty_string)
    |> validate_change(:depends_on, &validate_keys/2)
    |> put_times(now)
  end

  def ended?(work_part), do: work_part.state in @ended_states

  defp validate_keys(field, keys),
    do: Enum.flat_map(keys, &Text.errors(field, &1 || "", :nonempty_string, 64))

  defp put_times(changeset, now) do
    case get_field(changeset, :state) do
      :started -> changeset |> put_started_at(now) |> put_change(:ended_at, nil)
      state when state in @ended_states -> put_ended_at(changeset, now)
      _planned -> put_change(changeset, :ended_at, nil)
    end
  end

  defp put_started_at(changeset, now),
    do: put_change(changeset, :started_at, get_field(changeset, :started_at) || now)

  defp put_ended_at(changeset, now) do
    if changed?(changeset, :state), do: put_change(changeset, :ended_at, now), else: changeset
  end
end
