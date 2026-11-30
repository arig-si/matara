defmodule Matara.Floors.Station do
  use Matara.Schema
  import Ecto.Changeset
  import Matara.Floors.Configuration

  alias Matara.Floors.Profile
  alias Matara.Text

  schema "stations" do
    belongs_to :revision, Matara.Floors.Revision
    belongs_to :group, Matara.Floors.StationGroup, type: Ecto.UUID
    field :name, :string
    field :title, :string
    field :job, :string
    field :prompt, :string
    field :position, :integer, default: 0
    field :skills, {:array, :string}, default: []
    embeds_many :profiles, Profile, on_replace: :delete
  end

  def changeset(station, attrs) do
    changeset =
      station
      |> cast(attrs, [:group_id, :name, :title, :job, :prompt, :position, :skills],
        empty_values: []
      )
      |> validate_required([:group_id, :name, :position])
      |> validate_key(:name)
      |> Text.validate(:title, 200)
      |> Text.validate(:job, 500)
      |> Text.validate(:prompt, 10_000)
      |> validate_number(:position,
        greater_than_or_equal_to: 0,
        less_than_or_equal_to: 9_223_372_036_854_775_807
      )
      |> validate_keys(:skills, 100)
      |> cast_profiles()
      |> unique_constraint([:revision_id, :name], error_key: :name)

    if changeset.valid?, do: validate_profiles(changeset), else: changeset
  end

  defp cast_profiles(changeset) do
    case changeset.params do
      %{"profiles" => profiles} when not is_list(profiles) ->
        add_error(changeset, :profiles, "must be a list")

      _ ->
        cast_embed(changeset, :profiles)
    end
  end

  defp validate_profiles(changeset) do
    case get_field(changeset, :profiles) do
      [] ->
        changeset

      profiles ->
        names = Enum.map(profiles, & &1.name)

        cond do
          Enum.uniq(names) != names ->
            add_error(changeset, :profiles, "must have unique names")

          Enum.count(profiles, & &1.recommended) != 1 ->
            add_error(changeset, :profiles, "must have exactly one recommended profile")

          true ->
            changeset
        end
    end
  end
end
