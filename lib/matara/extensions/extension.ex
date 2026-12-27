defmodule Matara.Extensions.Extension do
  @moduledoc false
  use Matara.OpenApi

  import Ecto.Changeset
  import Ecto.Query, only: [where: 2]
  import Matara.Access.Scope, only: [is_owner: 1]

  alias Matara.Text
  alias OpenApiSpex.Schema

  @identifier_pattern ~S"^(?=[a-z0-9.-]{1,253}$)[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$"
  @identifier_regex Regex.compile!(@identifier_pattern, [:dollar_endonly])
  @invalid_websocket_url "must be a ws:// or wss:// URL with a host"
  @invalid_enabled "must be true or false"
  @short_name_pattern "^[a-z0-9_]{1,32}$"
  @short_name_regex Regex.compile!(@short_name_pattern, [:dollar_endonly])
  @invalid_short_name "must be 1 to 32 lowercase letters, digits or underscores"
  @short_name_taken "is taken by another Extension; register with another short_name"
  @no_websocket_url "cannot be true while websocket_url is empty; register the Extension again with its websocket_url"

  @primary_key false
  schema "extensions" do
    field :identifier, :string, primary_key: true
    field :title, :string
    field :short_name, :string
    field :websocket_url, :string
    field :enabled, :boolean, default: true
    field :ciphertext, :binary, redact: true
    field :registered_at, :utc_datetime_usec
    field :key, :string, virtual: true, redact: true
  end

  open_api_property(
    key: :identifier,
    schema: %Schema{type: :string, minLength: 1, maxLength: 253, pattern: @identifier_pattern}
  )

  open_api_property(key: :title, schema: required_text(200))

  open_api_property(
    key: :short_name,
    schema: %Schema{
      type: :string,
      minLength: 1,
      maxLength: 32,
      pattern: @short_name_pattern,
      description:
        "What the names of the Extension's tools start with for agents, such as `grok` in `grok__x_search`. Made from the title when the Extension has none and none is given, and kept from then on."
    }
  )

  open_api_property(
    key: :websocket_url,
    schema: %Schema{
      type: :string,
      format: :uri,
      description: "The address Matara connects to: a ws:// or wss:// URL with a host."
    }
  )

  open_api_property(
    key: :enabled,
    schema: %Schema{
      type: :boolean,
      default: true,
      description: "Whether Matara connects to the Extension and calls it."
    }
  )

  open_api_property(key: :registered_at, schema: timestamp())

  open_api_property(
    key: :key,
    schema: %Schema{
      type: :string,
      minLength: 43,
      maxLength: 43,
      pattern: "^[A-Za-z0-9_-]{43}$",
      description: "Credential disclosed only in the successful registration response."
    }
  )

  @fields [:identifier, :title, :short_name, :websocket_url, :enabled, :registered_at]

  open_api_schema(
    title: "Extension",
    description: "A registered Extension.",
    properties: @fields,
    required: @fields
  )

  open_api_schema(
    title: "ExtensionRegistration",
    description: "An Extension as its registration returns it, with its key.",
    properties: @fields ++ [:key],
    required: @fields ++ [:key]
  )

  def readable_by(queryable, scope) when is_owner(scope), do: queryable
  def readable_by(queryable, _scope), do: where(queryable, false)

  def changeset(extension, attrs) do
    extension
    |> cast(attrs, [:identifier, :title, :short_name, :websocket_url, :enabled],
      message: fn
        :websocket_url, _meta -> @invalid_websocket_url
        :enabled, _meta -> @invalid_enabled
        _field, _meta -> nil
      end
    )
    |> validate_required([:identifier], message: "is invalid")
    |> validate_required([:title])
    |> validate_required([:enabled], message: @invalid_enabled)
    |> validate_required([:websocket_url], message: @invalid_websocket_url)
    |> Text.validate(:title, 200)
    |> validate_format(:identifier, @identifier_regex, message: "is invalid")
    |> validate_change(:websocket_url, fn :websocket_url, url ->
      if websocket_url?(url), do: [], else: [websocket_url: @invalid_websocket_url]
    end)
    |> put_short_name()
    |> validate_format(:short_name, @short_name_regex, message: @invalid_short_name)
    |> unique_constraint(:short_name, message: @short_name_taken)
  end

  defp put_short_name(changeset) do
    case {get_field(changeset, :short_name), get_change(changeset, :title)} do
      {nil, title} when is_binary(title) ->
        put_change(changeset, :short_name, short_name(title))

      _given_or_invalid ->
        changeset
    end
  end

  def short_name(title) do
    title
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]/u, "_")
    |> String.slice(0, 32)
  end

  def enabled_changeset(%__MODULE__{websocket_url: url} = extension, attrs) do
    %{extension | enabled: nil}
    |> cast(attrs, [:enabled], message: fn _field, _meta -> @invalid_enabled end)
    |> validate_required([:enabled], message: @invalid_enabled)
    |> validate_change(:enabled, fn :enabled, enabled ->
      if enabled and url == "", do: [enabled: @no_websocket_url], else: []
    end)
  end

  def identifier_regex, do: @identifier_regex

  def identifier?(value) when is_binary(value), do: Regex.match?(@identifier_regex, value)
  def identifier?(_value), do: false

  def websocket_url?(value) when is_binary(value) do
    case URI.new(value) do
      {:ok, %URI{scheme: scheme, host: host, port: port}} ->
        scheme in ["ws", "wss"] and is_binary(host) and host != "" and
          (is_nil(port) or port in 1..65_535)

      {:error, _part} ->
        false
    end
  end

  def websocket_url?(_value), do: false
end
