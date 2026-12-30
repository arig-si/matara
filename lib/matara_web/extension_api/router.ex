defmodule MataraWeb.ExtensionAPI.Router do
  @moduledoc false

  alias MataraWeb.ExtensionAPI.FileHandler
  alias MataraWeb.ExtensionAPI.StorageHandler
  alias MataraWeb.ExtensionAPI.TimerHandler
  alias MataraWeb.ExtensionAPI.WorkbenchHandler
  alias MataraWeb.ExtensionAPI.WorkItemHandler

  @handlers [StorageHandler, TimerHandler, WorkbenchHandler, FileHandler, WorkItemHandler]

  def handlers do
    for handler <- @handlers, method <- handler.methods(), into: %{}, do: {method, handler}
  end
end
