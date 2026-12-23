defmodule Matara.Revisions.Station do
  @moduledoc false
  use Matara.Schema
  use Matara.OpenApi

  import Ecto.Changeset
  import Matara.Configuration

  alias Matara.Ids
  alias Matara.Revisions.ExtensionData
  alias Matara.Revisions.MCPServers
  alias Matara.Revisions.Profile
  alias Matara.Revisions.Worker
  alias Matara.Text
  alias Matara.TypedId

  schema "stations" do
    field :revision_id, TypedId, prefix: Ids.revision_prefix()
    belongs_to :revision, Matara.Revisions.Revision, define_field: false
    belongs_to :group, Matara.Revisions.StationGroup, type: Ecto.UUID
    field :name, :string
    field :title, :string
    field :job, :string
    field :prompt, :string
    field :position, :integer, default: 0
    field :skills, {:array, :string}, default: []
    field :mcp_servers, {:array, :map}, default: []
    field :extensions, ExtensionData, default: %{}
    field :setup, :string, redact: true
    embeds_many :profiles, Profile, on_replace: :delete
    embeds_one :worker, Worker, defaults_to_struct: true, on_replace: :update
    field :mcp_server_names, {:array, :string}, virtual: true
  end

  @headers %Schema{
    type: :object,
    additionalProperties: %Schema{oneOf: [text(), object(%{secret: key()})]}
  }

  @url %Schema{
    type: :string,
    format: :uri,
    description: "Absolute HTTP(S) URL without userinfo or a fragment."
  }

  open_api_property(key: :id, schema: uuid())
  open_api_property(key: :revision_id, schema: id(Ids.revision_prefix()))
  open_api_property(key: :group_id, schema: uuid())
  open_api_property(key: :name, schema: key())
  open_api_property(key: :title, schema: nullable(text(200)))
  open_api_property(key: :job, schema: nullable(text(500)))
  open_api_property(key: :prompt, schema: nullable(text(10_000)))
  open_api_property(key: :position, schema: integer(0))
  open_api_property(key: :skills, schema: keys(100))

  open_api_property(
    key: :mcp_servers,
    schema: array(object(%{name: key(), url: @url, headers: @headers}))
  )

  open_api_property(
    key: :extensions,
    schema: %Schema{
      type: :object,
      additionalProperties: %Schema{type: :object},
      description:
        "Opaque JSON objects keyed by Extension identifier. Each key must satisfy the " <>
          "ExtensionIdentifier schema. Replaces the whole map on update. " <>
          "Unsupported with any remote-acp Profile except to clear existing data."
    }
  )

  open_api_property(
    key: :setup,
    schema: %Schema{
      type: :string,
      nullable: true,
      description:
        "UTF-8 shell script without NUL. An empty string is a no-op script. " <>
          "Null clears the script. Strings are unsupported with any remote-acp Profile. " <>
          "Setup can pass environment values to the harness as NAME=value lines in MATARA_ENV_FILE."
    }
  )

  open_api_property(key: :profiles, schema: array(Matara.OpenApiSchema.ProfileResponse))

  open_api_property(
    key: :worker,
    schema: %{
      Matara.OpenApiSchema.WorkerResponse.schema()
      | description:
          "How the Station's work is done. Replaces the whole worker on update: " <>
            "a worker without workbench clears the Station's requirements."
    }
  )

  open_api_property(key: :mcp_server_names, schema: array(key()))

  @fields ~w(id revision_id group_id name title job prompt position skills mcp_servers extensions
             setup profiles worker)a

  open_api_schema(
    title: "Station",
    description: "A role in a Revision that does Work Items.",
    properties: @fields,
    required: @fields -- [:prompt]
  )

  @runtime_fields @fields -- [:mcp_servers]

  open_api_schema(
    title: "RuntimeStation",
    description: "A Station as the Runtime sees it: its MCP servers by name only.",
    properties: @runtime_fields ++ [:mcp_server_names],
    required: (@runtime_fields -- [:prompt]) ++ [:mcp_server_names]
  )

  @destination_fields ~w(id name title job profiles)a

  open_api_schema(
    title: "HandoffDestination",
    description: "A Station a Worker can hand off to, without its configuration.",
    properties: @destination_fields,
    required: @destination_fields
  )

  def with_mcp_server_names(%__MODULE__{} = station),
    do: %{station | mcp_server_names: Enum.map(station.mcp_servers, & &1["name"])}

  def harness_name(%__MODULE__{worker: %{llm: llm}}), do: llm.harness |> Map.keys() |> hd()

  def harness_settings(%__MODULE__{worker: %{llm: llm}}), do: llm.harness |> Map.values() |> hd()

  def required_labels(%__MODULE__{worker: %{llm: %{workbench: %{requires: requires}}}}),
    do: requires

  def required_labels(%__MODULE__{}), do: %{}

  def changeset(station, attrs) do
    changeset =
      station
      |> cast(
        attrs,
        [:group_id, :name, :title, :job, :prompt, :position, :skills, :extensions, :setup],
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
      |> validate_required(:extensions)
      |> Text.validate(:setup, nil)
      |> cast_profiles()
      |> cast_worker()
      |> cast_mcp_servers()
      |> unique_constraint([:revision_id, :name], error_key: :name)

    if changeset.valid? do
      changeset
      |> validate_profiles()
      |> validate_profile_mcp()
      |> validate_profile_declarations()
    else
      changeset
    end
  end

  defp validate_profile_declarations(changeset) do
    if Enum.any?(get_field(changeset, :profiles), &(&1.harness == "remote-acp")) do
      declared = [
        extensions:
          get_field(changeset, :extensions) != %{} or
            (Map.has_key?(changeset.params, "extensions") and changeset.data.extensions == %{}),
        setup: is_binary(get_field(changeset, :setup))
      ]

      Enum.reduce(declared, changeset, fn
        {field, true}, acc ->
          add_error(acc, field, "is unsupported with the remote-acp Profile harness")

        {_field, false}, acc ->
          acc
      end)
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

  defp cast_worker(changeset) do
    case changeset.params do
      %{"worker" => %{} = worker} ->
        params = Map.update(changeset.params, "worker", worker, &replacing/1)
        cast_embed(%{changeset | params: params}, :worker)

      %{"worker" => _} ->
        add_error(changeset, :worker, "must be an object with exactly one key, llm")

      _ ->
        changeset
    end
  end

  defp replacing(%{"llm" => %{} = llm} = worker),
    do: %{worker | "llm" => Map.put_new(llm, "workbench", nil)}

  defp replacing(worker), do: worker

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
