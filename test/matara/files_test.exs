defmodule Matara.FilesTest do
  use Matara.DataCase, async: true

  alias Matara.Accounts.Scope
  alias Matara.Files

  @floor_id Ecto.UUID.generate()
  @digest String.duplicate("a", 64)

  defp calls(scope) do
    [
      fn -> Files.files_query(scope) end,
      fn -> Files.get_file(scope, @floor_id, @digest) end,
      fn -> Files.file_exists?(scope, @floor_id, @digest) end,
      fn -> Files.file_metadata_by_digest(scope, @floor_id, [@digest]) end,
      fn -> Files.floor_files(scope, @floor_id) end,
      fn -> Files.remove_floor_files(scope, @floor_id) end,
      fn ->
        Files.stream_file(scope, %{storage_key: {@floor_id, @digest}}, nil, fn _, acc -> acc end)
      end,
      fn -> Files.with_uploads(scope, @floor_id, [], fn _batch -> :ok end) end,
      fn ->
        Files.with_upload(scope, @floor_id, "/nonexistent", "text/plain", fn _ -> :ok end)
      end,
      fn -> Files.register_uploads(scope, @floor_id, {[], fn _ -> :ok end}) end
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
    assert {:ok, []} = Files.floor_files(Scope.system(), @floor_id)
    assert {:error, :not_found} = Files.get_file(Scope.system(), @floor_id, @digest)
  end

  test "no other context accepts the system scope" do
    assert {:error, :unauthenticated} = Matara.Accounts.refresh_scope(Scope.system())
  end
end
