defmodule MataraWeb.ExtensionAPI.Endpoint do
  @moduledoc false

  alias Matara.Extensions
  alias MataraWeb.ExtensionAPI.Router

  def child_spec(options) do
    handlers = Map.merge(Router.handlers(), Keyword.get(options, :handlers, %{}))
    Extensions.child_spec(Keyword.put(options, :handlers, handlers))
  end
end
