defmodule MataraWeb.Rest.V1.ExtensionControllerTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import OpenApiSpex.TestAssertions

  @registry "/extensions"
  @path @registry <> "/com.example.tickets"
  @address "https://tickets.example/api%2Fv1/"

  setup do
    {user, owner} = owner_fixture()
    %{user: user, owner: owner}
  end

  test "registry operations require an Owner and only PUT discloses the rotated key", ctx do
    viewer = user_token(user(:viewer)).token
    admin = user_token(user(:admin)).token
    runtime = runtime_fixture(ctx.user)

    assert runtime |> request(:get, @registry) |> json_response(403)
    assert runtime |> request(:put, @path, %{"address" => @address}) |> json_response(403)
    assert runtime |> request(:delete, @path) |> json_response(403)

    for credential <- [viewer, admin] do
      assert credential |> request(:get, @registry) |> json_response(403)
      assert credential |> request(:put, @path, %{"address" => @address}) |> json_response(403)
      assert_error_sent 404, fn -> request(credential, :delete, @path) end
    end

    assert nil |> request(:get, @registry) |> json_response(401)
    first = request(ctx.owner, :put, @path, %{"address" => @address})
    assert get_resp_header(first, "cache-control") == ["no-store"]
    assert_operation_response(first, "register_extension")

    first_record = json_response(first, 200)["data"]
    second_record = register(ctx.owner, @path, "http://localhost:8000")
    {first_key, _} = Map.pop!(first_record, "key")
    {second_key, metadata} = Map.pop!(second_record, "key")
    rotated? = first_key != second_key and valid_key?(first_key) and valid_key?(second_key)
    assert rotated?
    assert {:ok, _, 0} = DateTime.from_iso8601(metadata["registered_at"])

    resource(ctx.owner, :put, "/extensions/com.example.a", %{"address" => @address})
    list = request(ctx.owner, :get, @registry <> "?limit=1")
    assert_operation_response(list, "list_extensions")

    assert %{"data" => [%{"identifier" => "com.example.a"}], "next_after" => "com.example.a"} =
             json_response(list, 200)

    assert %{"data" => [^metadata], "next_after" => nil} =
             ctx.owner |> request(:get, @registry <> "?after=com.example.a") |> json_response(200)

    assert resource(ctx.owner, :delete, @path) == metadata
    assert_error_sent 404, fn -> request(ctx.owner, :delete, @path) end
  end

  test "validates identifiers and addresses while preserving the encoded base path", ctx do
    for identifier <- [
          "single",
          "Example.test",
          "foo.-bar",
          "foo.bar-",
          "foo..bar",
          String.duplicate("a", 64) <> ".test",
          Enum.join(List.duplicate(String.duplicate("a", 63), 4), ".")
        ] do
      assert %{"errors" => %{"identifier" => [_]}} =
               ctx.owner
               |> request(:put, "/extensions/#{identifier}", %{"address" => @address})
               |> json_response(422)
    end

    for address <- [
          nil,
          "https:///api",
          "ftp://tickets.example",
          "http://user@tickets.example",
          "http://tickets.example:",
          "http://tickets.example:0",
          "http://tickets.example:65536",
          "http://tickets.example/a b",
          "http://tickets.example/a%2",
          "http://tickets.example/\n",
          "http://tickets.example/?",
          "http://tickets.example/#"
        ] do
      assert %{"errors" => %{"address" => [_]}} =
               ctx.owner |> request(:put, @path, %{"address" => address}) |> json_response(422)
    end

    assert %{"errors" => %{"after" => _, "limit" => _}} =
             ctx.owner
             |> request(:get, @registry <> "?after=invalid&limit=101")
             |> json_response(422)

    address = "http://[::1]:65535/" <> String.duplicate("a", 2_049)
    assert %{"address" => ^address} = Map.delete(register(ctx.owner, @path, address), "key")
  end

  defp register(owner, path, address), do: resource(owner, :put, path, %{"address" => address})

  defp valid_key?(key),
    do: byte_size(key) == 43 and match?({:ok, <<_::256>>}, Base.url_decode64(key, padding: false))
end
