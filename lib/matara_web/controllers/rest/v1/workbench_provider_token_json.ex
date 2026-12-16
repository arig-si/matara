defmodule MataraWeb.Rest.V1.WorkbenchProviderTokenJSON do
  alias Matara.Access.AccessToken

  def index(%{tokens: tokens}), do: %{data: Enum.map(tokens, &data/1)}
  def create(%{token: token}), do: %{data: Map.put(data(token), :token, token.token)}

  defp data(token), do: %{id: token.id, name: token.name, issued_at: AccessToken.issued_at(token)}
end
