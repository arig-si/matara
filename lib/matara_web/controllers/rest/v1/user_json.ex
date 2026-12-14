defmodule MataraWeb.Rest.V1.UserJSON do
  def show(%{user: user}), do: %{data: Map.take(user, [:id, :email, :role])}

  def created(%{user: user}), do: %{data: Map.take(user, [:id, :email, :role, :password])}
end
