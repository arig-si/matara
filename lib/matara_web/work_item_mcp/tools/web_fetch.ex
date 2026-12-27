defmodule MataraWeb.WorkItemMcp.Tools.WebFetch do
  @moduledoc "Read a web page. Returns its title and its text, or in path the file in your Workbench that holds the text, and in provider who read it."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias Matara.Execution

  schema do
    field :url, :string, required: true, description: "The address of the page."

    field :provider, :string,
      description:
        "The provider to read the page with. Leave it out to use the first one that works. With a provider named, no other is tried."
  end

  @impl true
  def execute(params, frame),
    do: reply(frame, &Execution.fetch_web_page(&1, &1.subject_id, params))
end
