defmodule Matara.FilesTest do
  use Matara.DataCase, async: true

  alias Matara.Access.Scope
  alias Matara.Files

  @id Ecto.UUID.generate()
  @digest String.duplicate("a", 64)

  defp calls(scope) do
    [
      fn -> Files.get_file(scope, @id) end,
      fn -> Files.get_files(scope, [@id]) end,
      fn -> Files.copy_files(scope, [@id]) end,
      fn -> Files.delete_files(scope, [%{id: @id, sha256: @digest}]) end,
      fn -> Files.stream_file(scope, %{sha256: @digest}, nil, fn _, acc -> acc end) end,
      fn -> Files.with_uploads(scope, [], fn _batch -> :ok end) end,
      fn -> Files.with_upload(scope, "/nonexistent", "text/plain", fn _ -> :ok end) end,
      fn -> Files.register_uploads(scope, {[], fn _ -> :ok end}) end
    ]
  end

  test "refuses a person scope" do
    scope = %Scope{kind: :person, subject_id: Ecto.UUID.generate(), role: :owner}

    for call <- calls(scope), do: assert(call.() == {:error, :forbidden})
  end

  test "refuses a runner scope" do
    scope = %Scope{
      kind: :runner,
      subject_id: Ecto.UUID.generate(),
      station_id: Ecto.UUID.generate()
    }

    for call <- calls(scope), do: assert(call.() == {:error, :forbidden})
  end

  test "serves the system scope" do
    assert {:ok, %{}} = Files.get_files(Scope.system(), [@id])
    assert {:error, :not_found} = Files.get_file(Scope.system(), @id)
    assert {:error, :not_found} = Files.copy_files(Scope.system(), [@id])
  end

  test "refreshing the system scope returns it as is" do
    assert {:ok, Scope.system()} == Matara.CrossContext.refresh_scope(Scope.system())
  end
end
