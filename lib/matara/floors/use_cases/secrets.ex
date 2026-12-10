defmodule Matara.Floors.UseCases.Secrets do
  @moduledoc false
  import Ecto.Query

  alias Matara.Configuration
  alias Matara.Encryption
  alias Matara.Floors
  alias Matara.Floors.Queries
  alias Matara.Floors.Secret
  alias Matara.Floors.UseCases
  alias Matara.Input
  alias Matara.Page
  alias Matara.Repo

  @max_value_bytes 8192

  def list_secrets(scope, floor_id, page) do
    with :ok <- Bodyguard.permit(Floors, :list_secrets, scope),
         {:ok, floor} <- Queries.Floors.fetch_floor(floor_id) do
      floor.id
      |> Queries.Secrets.rows()
      |> select([secret], map(secret, [:name, :last_set_at]))
      |> Page.paginate(:name, page, &Function.identity/1, Configuration.key_pattern())
    end
  end

  def get_secret!(scope, floor_id, name) do
    with true <- Bodyguard.permit?(Floors, :get_secret, scope),
         true <- is_binary(name) and Configuration.key?(name),
         {:ok, floor} <- Queries.Floors.fetch_floor(floor_id) do
      Repo.get_by!(Queries.Secrets.rows(floor.id), name: name)
    else
      _ -> raise Ecto.NoResultsError, queryable: Secret
    end
  end

  def set_secret(scope, floor_id, name, value) do
    mutate(scope, floor_id, name, fn floor ->
      with :ok <- validate_value(value) do
        secret = %Secret{
          floor_id: floor.id,
          name: name,
          ciphertext: Encryption.encrypt(value, Queries.Secrets.salt()),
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

  defp mutate(scope, floor_id, name, write) do
    outermost? = not Repo.in_transaction?()

    result =
      Repo.transact(fn ->
        with :ok <- Bodyguard.permit(Floors, :write_secret, scope),
             :ok <- validate_name(name),
             {:ok, floor} <- Queries.Floors.lock_floor(floor_id, :update) do
          write.(floor)
        end
      end)

    if outermost? and match?({:ok, _}, result), do: UseCases.Floors.notify_change()
    result
  end

  defp validate_name(name) do
    if Configuration.key?(name), do: :ok, else: Input.invalid_input(:name, "is invalid")
  end

  defp validate_value(value) do
    if Configuration.http_field_value?(value) and byte_size(value) in 1..@max_value_bytes do
      :ok
    else
      Input.invalid_input(
        :value,
        "must be a nonempty ASCII HTTP header value of at most #{@max_value_bytes} bytes"
      )
    end
  end
end
