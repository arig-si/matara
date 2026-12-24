defmodule MataraOps.Secrets do
  @moduledoc false
  alias Matara.Encryption
  alias Matara.Extensions
  alias Matara.Floors
  alias Matara.Repo

  def reencrypt_all do
    Repo.transact(fn ->
      rows =
        for {row, salt} <- Floors.encrypted_secrets(),
            do: {row, salt, &Floors.replace_secret_ciphertext/2}

      rows =
        rows ++
          for {row, salt} <- Extensions.encrypted_keys(),
              do: {row, salt, &Extensions.replace_key_ciphertext/2}

      rows =
        rows ++
          for {row, salt} <- Extensions.encrypted_storage_values(),
              do: {row, salt, &Extensions.replace_storage_ciphertext/2}

      decrypted =
        Enum.map(rows, fn {row, salt, replace} ->
          {row, salt, replace, Encryption.decrypt(row.ciphertext, salt)}
        end)

      case Enum.count(decrypted, &(elem(&1, 3) == :error)) do
        0 ->
          replaced =
            for {row, salt, replace, {:ok, value}} <- decrypted do
              replace.(row, Encryption.encrypt(value, salt))
            end

          {:ok, Enum.sum(replaced)}

        unreadable ->
          {:error, unreadable}
      end
    end)
  end
end
