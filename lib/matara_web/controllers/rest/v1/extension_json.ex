defmodule MataraWeb.Rest.V1.ExtensionJSON do
  def show(%{extension: extension}),
    do: %{data: Map.take(extension, [:identifier, :address, :registered_at])}
end
