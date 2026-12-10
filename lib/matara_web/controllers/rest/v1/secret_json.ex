defmodule MataraWeb.Rest.V1.SecretJSON do
  def show(%{secret: secret}), do: %{data: Map.take(secret, [:name, :last_set_at])}
end
