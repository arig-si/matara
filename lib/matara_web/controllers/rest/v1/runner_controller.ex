defmodule MataraWeb.Rest.V1.RunnerController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Operations, only: [write: 5]

  alias Matara.Work

  plug :require_json_object

  def read_inbox(conn, scope, %{id: id}) do
    with {:ok, inbox} <- Work.read_inbox(scope, id), do: render(conn, :inbox, inbox: inbox)
  end

  def open_api_operation(:read_inbox) do
    write(:read_inbox, "Inbox", [:id], nil,
      description: "Reads and marks up to 100 entries for the runner's Work Item, oldest first."
    )
  end
end
