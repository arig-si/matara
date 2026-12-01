defmodule Matara.Floors.Secrets do
  @moduledoc "Floor secret metadata, Owner mutations and internal MCP header resolution."

  import Ecto.Query

  alias Matara.{Accounts, Floors, Repo}
  alias Matara.Accounts.Scope
  alias Matara.Floors.{Configuration, Floor, Secret}
  alias Matara.Work.{Input, Page}
  alias MataraWeb.Endpoint

  @salt "floor-mcp-secret:v1"
  @max_value_bytes 8192

  def list(scope, floor_id, page) do
    with {:ok, scope} <- Accounts.refresh_scope(scope),
         :ok <- require_person(scope),
         {:ok, floor} <- fetch_floor(Floor, floor_id) do
      floor.id
      |> rows()
      |> select([secret], map(secret, [:name, :last_set_at]))
      |> Page.list(:name, page, &Function.identity/1, Configuration.key_pattern())
    end
  end

  def list_references(scope, revision_id, page) do
    with {:ok, scope} <- Accounts.refresh_scope(scope),
         :ok <- require_person(scope),
         {:ok, revision} <- Floors.get_revision(scope, revision_id),
         {:ok, page} <-
           Page.slice(reference_names(revision.id), page, Configuration.key_pattern()) do
      set = stored_names(revision.floor_id, page.data)
      {:ok, %{page | data: Enum.map(page.data, &%{name: &1, set: MapSet.member?(set, &1)})}}
    end
  end

  def set(scope, floor_id, name, value) do
    mutate(scope, floor_id, name, fn floor ->
      with :ok <- validate_value(value) do
        secret = %Secret{
          floor_id: floor.id,
          name: name,
          ciphertext: Phoenix.Token.encrypt(Endpoint, @salt, value),
          last_set_at: DateTime.utc_now(:microsecond)
        }

        with {:ok, saved} <-
               Repo.insert(secret,
                 conflict_target: [:floor_id, :name],
                 on_conflict: {:replace, [:ciphertext, :last_set_at]}
               ) do
          {:ok, Map.take(saved, [:name, :last_set_at])}
        end
      end
    end)
  end

  def delete(scope, floor_id, name) do
    mutate(scope, floor_id, name, fn floor ->
      query =
        from secret in rows(floor.id),
          where: secret.name == ^name,
          select: map(secret, [:name, :last_set_at])

      case Repo.delete_all(query) do
        {1, [metadata]} -> {:ok, metadata}
        {0, []} -> {:error, :not_found}
      end
    end)
  end

  def check_references(floor_id, revision_id) do
    references = Floors.mcp_secret_references(revision_id)
    names = Enum.map(references, &elem(&1, 1)) |> Enum.uniq()
    set = stored_names(floor_id, names)

    case Enum.find(references, fn {_station, name} -> not MapSet.member?(set, name) end) do
      nil ->
        :ok

      {station, name} ->
        {:error, {:rule, "Station #{station} requires Floor secret #{name}, which is not set."}}
    end
  end

  @doc "Resolves a trusted Station declaration for one proxy dispatch."
  def resolve_headers(floor_id, headers) do
    names = Enum.flat_map(headers, &header_reference/1) |> Enum.uniq() |> Enum.sort()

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

  defp reference_names(revision_id) do
    revision_id
    |> Floors.mcp_secret_references()
    |> Enum.map(&elem(&1, 1))
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp header_reference({_header, %{"secret" => name}}), do: [name]
  defp header_reference({_header, value}) when is_binary(value), do: []

  defp header_value(%{"secret" => name}, values), do: Map.fetch!(values, name)
  defp header_value(value, _values) when is_binary(value), do: value

  defp decrypt_values(ciphertexts, names) do
    Enum.reduce_while(names, {:ok, %{}}, fn name, {:ok, values} ->
      case Phoenix.Token.decrypt(Endpoint, @salt, Map.fetch!(ciphertexts, name),
             max_age: :infinity
           ) do
        {:ok, value} when is_binary(value) -> {:cont, {:ok, Map.put(values, name, value)}}
        _error -> {:halt, {:error, :secret_unavailable}}
      end
    end)
  end

  defp mutate(scope, floor_id, name, write) do
    outermost? = not Repo.in_transaction?()

    result =
      Repo.transact(fn ->
        with {:ok, scope} <- owner_scope(scope),
             :ok <- validate_name(name),
             {:ok, floor} <- fetch_floor(lock(Floor, "FOR UPDATE"), floor_id),
             {:ok, _scope} <- owner_scope(scope) do
          write.(floor)
        end
      end)

    if outermost? and match?({:ok, _}, result), do: Floors.notify_change()
    result
  end

  defp owner_scope(scope) do
    case Accounts.refresh_scope(scope) do
      {:ok, %Scope{kind: :person, role: :owner} = scope} -> {:ok, scope}
      {:ok, _scope} -> {:error, :forbidden}
      error -> error
    end
  end

  defp require_person(%Scope{kind: :person}), do: :ok
  defp require_person(_scope), do: {:error, :forbidden}

  defp fetch_floor(query, id) do
    with {:ok, id} <- Input.parse_id(id),
         %Floor{} = floor <- Repo.get(query, id) do
      {:ok, floor}
    else
      _ -> {:error, :not_found}
    end
  end

  defp validate_name(name) do
    if Configuration.key?(name), do: :ok, else: Input.invalid(:name, "is invalid")
  end

  defp validate_value(value) do
    if Configuration.http_field_value?(value) and byte_size(value) in 1..@max_value_bytes do
      :ok
    else
      Input.invalid(
        :value,
        "must be a nonempty ASCII HTTP header value of at most #{@max_value_bytes} bytes"
      )
    end
  end

  defp stored_names(_floor_id, []), do: MapSet.new()

  defp stored_names(floor_id, names) do
    floor_id
    |> named_rows(names)
    |> select([secret], secret.name)
    |> Repo.all()
    |> MapSet.new()
  end

  defp rows(floor_id), do: from(secret in Secret, where: secret.floor_id == ^floor_id)
  defp named_rows(floor_id, names), do: where(rows(floor_id), [secret], secret.name in ^names)
end
