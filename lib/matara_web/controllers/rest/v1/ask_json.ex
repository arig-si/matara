defmodule MataraWeb.Rest.V1.AskJSON do
  alias MataraWeb.Shared.Views.Ask

  def index(%{page: page}), do: %{page | data: Enum.map(page.data, &Ask.show/1)}

  def show(%{ask: ask}), do: %{data: Ask.show(ask)}
end
