defmodule Matara.DataCase do
  @moduledoc """
  This module defines the setup for tests requiring
  access to the application's data layer.

  You may define functions here to be used as helpers in
  your tests.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. If you are using
  PostgreSQL, you can even run database tests asynchronously
  by setting `use Matara.DataCase, async: true`, although
  this option is not recommended for other databases.
  """

  use ExUnit.CaseTemplate

  alias Ecto.Adapters.SQL.Sandbox
  alias EventSourcing.Sandbox, as: EventSandbox
  alias Matara.Ids

  using do
    quote do
      import Ecto
      import Ecto.Changeset
      import Ecto.Query
      import Matara.DataCase
      import Matara.RevisionsFixtures
      import Matara.RuntimeFixtures
      import Matara.WorkFixtures

      alias Matara.Repo
    end
  end

  setup tags do
    Matara.DataCase.setup_sandbox(tags)
    :ok
  end

  @doc """
  Sets up the sandbox based on the test tags, and the test's own partitions.
  """
  def setup_sandbox(tags) do
    pid = Sandbox.start_owner!(Matara.Repo, shared: not tags[:async])
    on_exit(fn -> Sandbox.stop_owner(pid) end)

    for partition <- [Matara.Work.Partition.name(), Matara.Runtime.Partition.name()],
        do: create_partition(partition)

    :ok
  end

  def create_partition(partition),
    do: Matara.EventStore.create_partition(EventSandbox.partition(Matara.Repo, partition))

  @doc """
  A helper that transforms changeset errors into a map of messages.

      assert {:error, changeset} = Accounts.create_user(%{password: "short"})
      assert "password is too short" in errors_on(changeset).password
      assert %{password: ["password is too short"]} = errors_on(changeset)

  """
  def missing_work_order_id, do: to_string(Ids.new_work_order_id())

  def missing_work_item_id, do: to_string(Ids.new_work_item_id())

  def missing_ask_id, do: to_string(Ids.new_ask_id())

  def errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  end
end
