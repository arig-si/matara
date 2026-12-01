defmodule Matara.Floors.Station do
  use Matara.Schema
  import Ecto.Changeset
  import Matara.Floors.Configuration

  alias Matara.Floors.{MCPServers, Profile}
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
    field :mcp_servers, {:array, :map}, default: []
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
      |> cast_mcp_servers()
      |> unique_constraint([:revision_id, :name], error_key: :name)

    if changeset.valid? do
      changeset
      |> validate_profiles()
      |> validate_profile_mcp()
    else
      changeset
    end
  end

  defp cast_profiles(changeset) do
    case changeset.params do
      %{"profiles" => profiles} when not is_list(profiles) ->
        add_error(changeset, :profiles, "must be a list")

      %{"profiles" => _} ->
        cast_embed(changeset, :profiles)

      _ ->
        profiles = Enum.map(changeset.data.profiles, &Profile.settings_changeset/1)

        if Enum.all?(profiles, & &1.valid?),
          do: changeset,
          else: put_embed(changeset, :profiles, profiles)
    end
  end

  defp cast_mcp_servers(changeset) do
    case changeset.params do
      %{"mcp_servers" => servers} ->
        case MCPServers.normalize(servers) do
          {:ok, normalized} -> put_change(changeset, :mcp_servers, normalized)
          {:error, message} -> add_error(changeset, :mcp_servers, message)
        end

      _ ->
        changeset
    end
  end

  defp validate_profile_mcp(changeset) do
    servers = get_field(changeset, :mcp_servers)
    profiles = get_field(changeset, :profiles)
    names = MapSet.new(servers, & &1["name"])

    unsupported = Enum.find(profiles, &(not MCPServers.supported_harness?(&1.harness)))

    changeset =
      if servers != [] && unsupported do
        add_error(
          changeset,
          :mcp_servers,
          "is unsupported with the %{harness} Profile harness",
          harness: unsupported.harness
        )
      else
        changeset
      end

    for %Profile{harness: "codex", harness_settings: settings} = profile <- profiles,
        server <- (settings || %{}) |> Map.get("mcp_approvals", %{}) |> Map.keys() |> Enum.sort(),
        not MapSet.member?(names, server),
        reduce: changeset do
      acc ->
        add_error(
          acc,
          :profiles,
          "harness_settings mcp_approvals.%{server} must name a declared server (Profile %{profile})",
          server: server,
          profile: profile.name
        )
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
