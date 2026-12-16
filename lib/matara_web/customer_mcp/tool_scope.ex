defmodule MataraWeb.CustomerMcp.ToolScope do
  @moduledoc false

  alias Matara.CrossContext

  def refresh_scope(scope) do
    case CrossContext.refresh_scope(scope) do
      {:ok, scope} -> {:ok, scope}
      {:error, _reason} -> {:error, :unauthenticated}
    end
  end
end
