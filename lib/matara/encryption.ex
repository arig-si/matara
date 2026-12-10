defmodule Matara.Encryption do
  @moduledoc false
  def encrypt(value, salt), do: Phoenix.Token.encrypt(current_key(), salt, value)

  def decrypt(ciphertext, salt) do
    [current_key(), Application.get_env(:matara, :secrets_key_previous)]
    |> Enum.reject(&is_nil/1)
    |> Enum.find_value(:error, fn key ->
      case Phoenix.Token.decrypt(key, salt, ciphertext, max_age: :infinity) do
        {:ok, value} when is_binary(value) -> {:ok, value}
        _error -> nil
      end
    end)
  end

  defp current_key, do: Application.fetch_env!(:matara, :secrets_key)
end
