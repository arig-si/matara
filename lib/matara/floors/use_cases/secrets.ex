defmodule Matara.Floors.UseCases.Secrets do
  @moduledoc false
  import Ecto.Query

  alias Matara.Configuration
  alias Matara.Encryption
  alias Matara.Floors
  alias Matara.Floors.Queries
  alias Matara.Floors.Secret
  alias Matara.Floors.UseCases
  alias Matara.Page
  alias Matara.Repo

  @salt "floor-mcp-secret:v1"

  def resolve_secret_headers(floor_id, headers) do
    names = Secret.referenced_names(headers)

    ciphertexts =
      floor_id
      |> Queries.Secrets.named_rows(names)
      |> select([secret], {secret.name, secret.ciphertext})
      |> Repo.all()
      |> Map.new()

    with nil <- Enum.find(names, &(not Map.has_key?(ciphertexts, &1))),
         {:ok, values} <- decrypt_values(ciphertexts, names) do
      {:ok, Secret.fill_headers(headers, values)}
    else
      {:error, :secret_unavailable} = error -> error
      name when is_binary(name) -> {:error, {:missing_secret, name}}
    end
  end

  def stored_secret_names(_floor_id, []), do: MapSet.new()

  def stored_secret_names(floor_id, names) do
    floor_id
    |> Queries.Secrets.named_rows(names)
    |> select([secret], secret.name)
    |> Repo.all()
    |> MapSet.new()
  end

  def encrypted_secrets, do: Repo.all(from s in Secret, select: {s, ^@salt})

  def list_secrets(scope, floor_id, page) do
    with :ok <- Bodyguard.permit(Floors, :list_secrets, scope),
         {:ok, floor} <- UseCases.Floors.fetch_floor(floor_id) do
      floor.id
      |> Queries.Secrets.rows()
      |> select([secret], map(secret, [:name, :last_set_at]))
      |> Page.paginate(:name, page, &Function.identity/1, Configuration.key_pattern())
    end
  end

  def get_secret!(scope, floor_id, name) do
    with true <- Bodyguard.permit?(Floors, :get_secret, scope),
         true <- is_binary(name) and Configuration.key?(name),
         {:ok, floor} <- UseCases.Floors.fetch_floor(floor_id) do
      Repo.get_by!(Queries.Secrets.rows(floor.id), name: name)
    else
      _ -> raise Ecto.NoResultsError, queryable: Secret
    end
  end

  def set_secret(scope, floor_id, name, value) do
    mutate(scope, floor_id, name, fn floor ->
      with :ok <- Secret.validate_value(value) do
        secret = %Secret{
          floor_id: floor.id,
          name: name,
          ciphertext: Encryption.encrypt(value, @salt),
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

  def delete_secret(scope, %Secret{} = secret) do
    with :ok <- Bodyguard.permit(Floors, :delete_secret, scope, secret),
         {:ok, deleted} <- Repo.delete(secret) do
      if !Repo.in_transaction?(), do: UseCases.Floors.notify_change()
      {:ok, deleted}
    end
  end

  def replace_secret_ciphertext(%Secret{} = secret, ciphertext) do
    secret |> Ecto.Changeset.change(ciphertext: ciphertext) |> Repo.update!()
  end

  defp decrypt_values(ciphertexts, names) do
    Enum.reduce_while(names, {:ok, %{}}, fn name, {:ok, values} ->
      case Encryption.decrypt(Map.fetch!(ciphertexts, name), @salt) do
        {:ok, value} -> {:cont, {:ok, Map.put(values, name, value)}}
        :error -> {:halt, {:error, :secret_unavailable}}
      end
    end)
  end

  defp mutate(scope, floor_id, name, write) do
    outermost? = not Repo.in_transaction?()

    result =
      Repo.transact(fn ->
        with :ok <- Bodyguard.permit(Floors, :write_secret, scope),
             :ok <- Secret.validate_name(name),
             {:ok, floor} <- UseCases.Floors.lock_floor(floor_id, :update) do
          write.(floor)
        end
      end)

    if outermost? and match?({:ok, _}, result), do: UseCases.Floors.notify_change()
    result
  end
end
