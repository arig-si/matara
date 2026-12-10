defmodule MataraWeb.Rest.V1.AskJSON do
  alias MataraWeb.WorkJson

  def index(%{page: page}), do: %{page | data: Enum.map(page.data, &WorkJson.ask/1)}

  def show(%{ask: ask}), do: %{data: WorkJson.ask(ask)}
end
