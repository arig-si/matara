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
  alias Matara.Repo

  using do
    quote do
      alias Matara.Repo

      import Ecto
      import Ecto.Changeset
      import Ecto.Query
      import Matara.DataCase
    end
  end

  setup tags do
    Matara.DataCase.setup_sandbox(tags)
    :ok
  end

  @doc """
  Sets up the sandbox based on the test tags.
  """
  def setup_sandbox(tags) do
    pid = Ecto.Adapters.SQL.Sandbox.start_owner!(Matara.Repo, shared: not tags[:async])
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)

    if tags[:async], do: isolate_history_counter()
    :ok
  end

  defp isolate_history_counter do
    # The production counter holds a row lock through commit. In an async sandbox
    # that would block other owners until the entire test rolls back.
    Repo.query!("SET LOCAL search_path TO pg_temp, \"$user\", public")

    Repo.query!("""
    CREATE TEMP TABLE history_counter (LIKE public.history_counter INCLUDING INDEXES)
    ON COMMIT DROP
    """)

    # History events still share a unique index, so give each backend its own range.
    Repo.query!("""
    INSERT INTO history_counter (id, seq)
    SELECT id, pg_backend_pid()::bigint * 1000000 FROM public.history_counter
    """)
  end

  @doc """
  A helper that transforms changeset errors into a map of messages.

      assert {:error, changeset} = Accounts.create_user(%{password: "short"})
      assert "password is too short" in errors_on(changeset).password
      assert %{password: ["password is too short"]} = errors_on(changeset)

  """
  def errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  end
end
