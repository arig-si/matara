defmodule MataraWeb.WorkItemMcp.Tools.WebSearch do
  @moduledoc "Search the web. Returns the title, url and snippet of each result, in answer what the provider wrote from them if it writes one, and in provider who searched. `errors` says which providers were tried before and why they failed."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias Matara.Execution

  schema do
    field :query, :string, required: true, description: "What to search for."

    field :limit, :integer, min: 1, default: 5, description: "How many results you want."

    field :provider, :string,
      description:
        "The provider to search with. Leave it out to use the first one that works. With a provider named, no other is tried."
  end

  @impl true
  def execute(params, frame), do: reply(frame, &Execution.search_web(&1, params))
end
