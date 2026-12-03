defmodule Matara.Files.S3Test do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures, only: [owner_fixture: 0, request: 4, resource: 4]

  import Ecto.Query

  alias Matara.Accounts.Scope
  alias Matara.Files

  @tag :tmp_dir
  test "streams Files through Matara and cleans up the bucket", %{tmp_dir: dir} do
    data = :binary.copy(<<0, 255>>, 70_000)
    digest = Base.encode16(:crypto.hash(:sha256, data), case: :lower)
    upload = %Plug.Upload{path: Path.join(dir, "upload"), filename: "upload"}
    File.write!(upload.path, data)
    object = start_supervised!({Agent, fn -> nil end})
    plug = {__MODULE__, {object, ["bucket", "files", digest]}}
    server = start_supervised!({Bandit, plug: plug, ip: {127, 0, 0, 1}, port: 0})
    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)

    credentials = [access_key_id: "test", secret_access_key: "secret", region: "test-region"]
    config = [endpoint: "http://127.0.0.1:#{port}", bucket: "bucket"] ++ credentials
    previous = Application.get_env(:matara, :file_storage)
    files_dir = System.get_env("MATARA_FILES_DIR")
    Application.put_env(:matara, :file_storage, {Files.Storage.S3, config})
    System.put_env("MATARA_FILES_DIR", upload.path)

    on_exit(fn ->
      if files_dir,
        do: System.put_env("MATARA_FILES_DIR", files_dir),
        else: System.delete_env("MATARA_FILES_DIR")

      if previous,
        do: Application.put_env(:matara, :file_storage, previous),
        else: Application.delete_env(:matara, :file_storage)
    end)

    {owner, token} = owner_fixture()
    scope = Scope.for_user(owner)
    %{"id" => first} = resource(token, :post, "/floors", %{"name" => "First"})
    %{"id" => second} = resource(token, :post, "/floors", %{"name" => "Second"})
    size = byte_size(data)
    assert {:ok, %{sha256: ^digest, size: ^size}} = Matara.Floors.put_file(scope, first, upload)
    assert {:ok, %{sha256: ^digest, size: ^size}} = Matara.Floors.put_file(scope, second, upload)
    assert {:ok, _} = Matara.Floors.delete_floor(scope, first)
    hard_delete(first)
    conn = request(token, :get, "/floors/#{second}/files/#{digest}", %{})
    assert response(conn, 200) == data
    assert get_resp_header(conn, "content-length") == [Integer.to_string(size)]
    assert {:ok, _} = Matara.Floors.delete_floor(scope, second)
    hard_delete(second)
    assert Agent.get(object, & &1) == nil
  end

  # Makes the deleted Floor old enough and runs the hard delete.
  defp hard_delete(floor) do
    deleted_at = DateTime.add(DateTime.utc_now(), -13, :hour)

    Matara.Repo.update_all(from(f in Matara.Floors.Floor, where: f.id == ^floor),
      set: [deleted_at: deleted_at]
    )

    assert {:ok, ^floor} = Matara.Floors.hard_delete_floor(Scope.system(), floor)
  end

  def init(opts), do: opts

  def call(conn, {object, path}) do
    assert conn.path_info == path
    assert [authorization] = get_req_header(conn, "authorization")
    assert authorization =~ "AWS4-HMAC-SHA256 Credential=test/"
    assert authorization =~ "/test-region/s3/aws4_request"

    case conn.method do
      "PUT" ->
        {:ok, body, conn} = read_body(conn, length: 200_000)
        Agent.update(object, fn _ -> body end)
        send_resp(conn, 200, "")

      "GET" ->
        send_resp(conn, 200, Agent.get(object, & &1))

      "DELETE" ->
        Agent.update(object, fn _ -> nil end)
        send_resp(conn, 204, "")
    end
  end
end
