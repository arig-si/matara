defmodule Matara.Floors.Queries.Secrets do
  @moduledoc false
  import Ecto.Query

  alias Matara.Encryption
  alias Matara.Floors.Secret
  alias Matara.Repo

  @salt "floor-mcp-secret:v1"

  def resolve_secret_headers(floor_id, headers) do
    names = headers |> Enum.flat_map(&header_reference/1) |> Enum.uniq() |> Enum.sort()

    ciphertexts =
      floor_id
      |> named_rows(names)
      |> select([secret], {secret.name, secret.ciphertext})
      |> Repo.all()
      |> Map.new()

    with nil <- Enum.find(names, &(not Map.has_key?(ciphertexts, &1))),
         {:ok, values} <- decrypt_values(ciphertexts, names) do
      resolved =
        Enum.map(headers, fn {header, value} ->
          {String.downcase(header, :ascii), header_value(value, values)}
        end)

      {:ok, Enum.sort(resolved)}
    else
      {:error, :secret_unavailable} = error -> error
      name when is_binary(name) -> {:error, {:missing_secret, name}}
    end
  end

  defp header_reference({_header, %{"secret" => name}}), do: [name]
  defp header_reference({_header, value}) when is_binary(value), do: []

  defp header_value(%{"secret" => name}, values), do: Map.fetch!(values, name)
  defp header_value(value, _values) when is_binary(value), do: value

  defp decrypt_values(ciphertexts, names) do
    Enum.reduce_while(names, {:ok, %{}}, fn name, {:ok, values} ->
      case Encryption.decrypt(Map.fetch!(ciphertexts, name), @salt) do
        {:ok, value} -> {:cont, {:ok, Map.put(values, name, value)}}
        :error -> {:halt, {:error, :secret_unavailable}}
      end
    end)
  end

  def stored_secret_names(_floor_id, []), do: MapSet.new()

  def stored_secret_names(floor_id, names) do
    floor_id
    |> named_rows(names)
    |> select([secret], secret.name)
    |> Repo.all()
    |> MapSet.new()
  end

  def salt, do: @salt

  def encrypted_secrets, do: Repo.all(from s in Secret, select: {s, ^@salt})

  def rows(floor_id), do: from(secret in Secret, where: secret.floor_id == ^floor_id)
  def named_rows(floor_id, names), do: where(rows(floor_id), [secret], secret.name in ^names)
end
