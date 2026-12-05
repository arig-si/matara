defmodule Matara.Floors.UseCases.Secrets do
  import Ecto.Query
  import Matara.Access.Scope, only: [is_owner: 1]

  alias Matara.{Encryption, Repo}
  alias Matara.Access.Scope
  alias Matara.Floors.{Queries, Secret, UseCases}
  alias Matara.Configuration
  alias Matara.Input
  alias Matara.Page

  @max_value_bytes 8192

  def list_secrets(scope, floor_id, page) do
    with :ok <- authorize(scope, :list_secrets),
         {:ok, floor} <- Queries.Floors.fetch_floor(floor_id) do
      floor.id
      |> Queries.Secrets.rows()
      |> select([secret], map(secret, [:name, :last_set_at]))
      |> Page.paginate(:name, page, &Function.identity/1, Configuration.key_pattern())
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

  def delete_secret(scope, floor_id, name) do
    mutate(scope, floor_id, name, fn floor ->
      query =
        from secret in Queries.Secrets.rows(floor.id),
          where: secret.name == ^name,
          select: map(secret, [:name, :last_set_at])

      case Repo.delete_all(query) do
        {1, [metadata]} -> {:ok, metadata}
        {0, []} -> {:error, :not_found}
      end
    end)
  end

  def reencrypt_all do
    Repo.transact(fn ->
      secrets = Repo.all(from s in Secret, select: {s, ^Queries.Secrets.salt()})

      salt = Matara.Extensions.salt()
      extensions = Repo.all(from e in Matara.Extensions.Extension, select: {e, ^salt})

      rows = secrets ++ extensions

      decrypted =
        Enum.map(rows, fn {row, salt} -> {row, salt, Encryption.decrypt(row.ciphertext, salt)} end)

      case Enum.count(decrypted, &(elem(&1, 2) == :error)) do
        0 ->
          for {row, salt, {:ok, value}} <- decrypted do
            row
            |> Ecto.Changeset.change(ciphertext: Encryption.encrypt(value, salt))
            |> Repo.update!()
          end

          {:ok, length(rows)}

        unreadable ->
          {:error, unreadable}
      end
    end)
  end

  defp mutate(scope, floor_id, name, write) do
    outermost? = not Repo.in_transaction?()

    result =
      Repo.transact(fn ->
        with :ok <- authorize(scope, :write_secret),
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

  defp authorize(%Scope{kind: :person}, :list_secrets), do: :ok
  defp authorize(scope, :write_secret) when is_owner(scope), do: :ok
  defp authorize(_scope, _action), do: {:error, :forbidden}
end
