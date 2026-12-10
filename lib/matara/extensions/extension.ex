defmodule Matara.Extensions.Extension do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  @identifier_pattern ~S"^(?=[a-z0-9.-]{1,253}$)[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$"
  @identifier_regex Regex.compile!(@identifier_pattern, [:dollar_endonly])
  @invalid_address "must be an absolute HTTP(S) URL without credentials, a query, or a fragment"

  @primary_key false
  schema "extensions" do
    field :identifier, :string, primary_key: true
    field :address, :string
    field :ciphertext, :binary, redact: true
    field :registered_at, :utc_datetime_usec
  end

  def changeset(extension, attrs) do
    extension
    |> cast(attrs, [:identifier, :address],
      message: fn field, _meta -> if field == :address, do: @invalid_address end
    )
    |> validate_required([:identifier], message: "is invalid")
    |> validate_required([:address], message: @invalid_address)
    |> validate_format(:identifier, @identifier_regex, message: "is invalid")
    |> validate_change(:address, fn :address, address ->
      if address?(address), do: [], else: [address: @invalid_address]
    end)
  end

  def identifier_pattern, do: @identifier_pattern
  def identifier_regex, do: @identifier_regex

  def identifier?(value) when is_binary(value), do: Regex.match?(@identifier_regex, value)
  def identifier?(_value), do: false

  def address?(value) when is_binary(value) do
    with false <- Regex.match?(~r/[^\x21-\x7e]|%(?![a-fA-F0-9]{2})/, value),
         false <- Regex.match?(~r{\Ahttps?://[^/]+:(?:/|\z)}i, value),
         {:ok,
          %URI{scheme: scheme, host: host, port: port, userinfo: nil, query: nil, fragment: nil}} <-
           URI.new(value) do
      scheme in ["http", "https"] and is_binary(host) and host != "" and
        port in 1..65_535
    else
      _ -> false
    end
  end

  def address?(_value), do: false
end
