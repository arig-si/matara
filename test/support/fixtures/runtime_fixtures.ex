defmodule Matara.RuntimeFixtures do
  @moduledoc false

  alias Matara.Access.Scope
  alias Matara.Runtime

  def approval_request_fixture(work_item_id, attrs \\ %{}) do
    {:ok, _} =
      Runtime.report_state(Scope.system(), work_item_id, %{"value" => "running", "run" => 1})

    {:ok, :created, approval_request} =
      Runtime.raise_approval_request(
        Scope.system(),
        work_item_id,
        Enum.into(attrs, %{
          "run" => 1,
          "request_id" => Ecto.UUID.generate(),
          "tool_name" => "Bash",
          "title" => "Run the tests",
          "offered_actions" => ["allow_once", "reject"],
          "arguments" => %{"command" => "mix test"}
        })
      )

    approval_request
  end
end
