defmodule Matara.Revisions.Profile do
  @moduledoc false
  use Matara.Schema
  use Matara.OpenApi

  import Ecto.Changeset
  import Matara.Configuration

  alias Matara.Revisions.HarnessSettings
  alias Matara.Text

  @primary_key {:id, Ecto.UUID, autogenerate: [version: 7]}
  embedded_schema do
    field :name, :string
    field :harness, :string
    field :model, :string
    field :when, :string
    field :effort, :string
    field :cost_hint, :string
    field :recommended, :boolean, default: false
    field :harness_settings, :map, default: %{}
  end

  open_api_property(key: :name, schema: key())
  open_api_property(key: :harness, schema: required_text(64))
  open_api_property(key: :model, schema: required_text(200))
  open_api_property(key: :when, schema: required_text(500))
  open_api_property(key: :effort, schema: nullable(text(32)))
  open_api_property(key: :cost_hint, schema: nullable(text(200)))
  open_api_property(key: :recommended, schema: boolean())
  open_api_property(key: :harness_settings, schema: configuration_object())

  @fields ~w(name harness model when effort cost_hint recommended harness_settings)a

  open_api_schema(
    title: "Profile",
    description: "A way a Station's agent can run.",
    properties: @fields,
    required: @fields -- [:harness_settings]
  )

  def changeset(profile, attrs) do
    profile
    |> cast(attrs, __schema__(:fields) -- [:id], empty_values: [])
    |> validate_required([:name, :harness, :model, :when, :recommended])
    |> validate_key(:name)
    |> Text.validate(:harness, 64, :nonempty_string)
    |> Text.validate(:model, 200, :nonempty_string)
    |> Text.validate(:when, 500, :nonempty_string)
    |> Text.validate(:effort, 32)
    |> Text.validate(:cost_hint, 200)
    |> validate_harness_settings()
  end

  def settings_changeset(profile), do: profile |> change() |> validate_harness_settings()

  def validate_settings(profile) do
    case apply_action(settings_changeset(profile), :validate) do
      {:ok, _profile} -> :ok
      {:error, _changeset} = error -> error
    end
  end

  defp validate_harness_settings(changeset) do
    changeset = validate_object(changeset, :harness_settings)

    if Keyword.has_key?(changeset.errors, :harness_settings) do
      changeset
    else
      harness = get_field(changeset, :harness)
      settings = get_field(changeset, :harness_settings)

      Enum.reduce(HarnessSettings.errors(harness, settings), changeset, fn {field, message},
                                                                           acc ->
        add_error(acc, :harness_settings, "%{setting} #{message}", setting: field)
      end)
    end
  end
end
