defmodule MataraWeb.Rest.SecretsTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import OpenApiSpex.TestAssertions
  import Phoenix.LiveViewTest

  alias Matara.{Floors, Repo, Revisions}

  setup do
    {owner, token} = owner_fixture()

    %{"id" => floor, "default_revision_id" => revision} =
      resource(token, :post, "/floors", %{"name" => "Sales Floor"})

    %{
      owner: owner,
      token: token,
      floor: floor,
      revision: revision,
      path: "/floors/#{floor}/secrets"
    }
  end

  test "only an Owner creates, replaces and deletes a Floor secret", %{token: token, path: path} do
    secret = path <> "/crm-token"
    admin = person_token(person(:admin)).token
    viewer = person_token(person(:viewer)).token
    assert request(admin, :put, secret, %{"value" => "Bearer denied"}) |> json_response(403)

    put = request(token, :put, secret, %{"value" => "Bearer first"})

    assert %{"data" => %{"name" => "crm-token", "last_set_at" => at} = metadata} =
             json_response(put, 200)

    assert map_size(metadata) == 2
    assert {:ok, _, 0} = DateTime.from_iso8601(at)
    assert_operation_response(put, "set_secret")
    assert request(admin, :put, secret, %{"value" => "Bearer denied"}) |> json_response(403)
    assert request(admin, :delete, secret) |> json_response(403)

    assert request(viewer, :get, path) |> json_response(200) == %{
             "data" => [metadata],
             "next_after" => nil
           }

    updated = resource(token, :put, secret, %{"value" => "Bearer replacement"})
    assert updated["last_set_at"] > at
    assert resource(token, :delete, secret) == updated
    assert request(token, :delete, secret) |> json_response(404)

    assert request(token, :get, path) |> json_response(200) == %{
             "data" => [],
             "next_after" => nil
           }
  end

  test "lists metadata in ASCII order with exclusive validated cursors", %{
    token: token,
    path: path
  } do
    for name <- ["crm0", "crm-token", "crm"] do
      resource(token, :put, path <> "/" <> name, %{"value" => "Bearer fixture"})
    end

    page = request(token, :get, path <> "?limit=2")

    assert %{
             "data" => [%{"name" => "crm"}, %{"name" => "crm-token"}],
             "next_after" => "crm-token"
           } = json_response(page, 200)

    assert_operation_response(page, "list_secrets")

    assert %{"data" => [%{"name" => "crm0"}], "next_after" => nil} =
             request(token, :get, path <> "?after=crm-token") |> json_response(200)

    assert %{"errors" => %{"after" => _, "limit" => _}} =
             request(token, :get, path <> "?after=CRM&limit=101") |> json_response(422)
  end

  test "invalid bodies and names are rejected without retaining or echoing submitted values", %{
    token: token,
    path: path
  } do
    sentinel = "Bearer crm fixture private value"

    for body <- [
          %{"value" => sentinel <> "\n"},
          %{"value" => sentinel <> "\u007f"},
          %{"value" => " " <> sentinel},
          %{"value" => sentinel <> "\t"},
          %{"value" => sentinel <> "é"},
          %{"value" => String.duplicate("x", 8193)},
          %{"value" => [sentinel]},
          %{"value" => sentinel, "extra" => sentinel},
          %{"value" => ""},
          %{}
        ] do
      conn = request(token, :put, path <> "/crm-token", body)
      assert %{"errors" => %{"value" => [_]}} = json_response(conn, 422)
      refute conn.resp_body =~ sentinel
      refute inspect(conn) =~ sentinel
    end

    assert %{"errors" => %{"name" => [_]}} =
             request(token, :put, path <> "/CRM", %{"value" => sentinel}) |> json_response(422)

    malformed =
      build_conn()
      |> put_req_header("authorization", "Bearer #{token}")
      |> put_req_header("content-type", "application/json")
      |> put("/rest/v1" <> path <> "/crm-token", ~s({"value":"#{sentinel}",))

    assert %{"errors" => %{"detail" => "Malformed request"}} = json_response(malformed, 400)
    refute inspect(malformed) =~ sentinel

    encoded_path = String.replace(path, "/secrets", "/se%63rets") <> "/crm-token"
    encoded = request(token, :put, encoded_path, %{"value" => sentinel})
    assert %{"data" => %{"name" => "crm-token"}} = json_response(encoded, 200)
    refute inspect(encoded) =~ sentinel

    repeated =
      build_conn()
      |> put_req_header("authorization", "Bearer #{token}")
      |> put_req_header("content-type", "application/json")
      |> put("/rest/v1" <> path <> "/crm-token", ~s({"value":"#{sentinel}","value":"second"}))

    assert %{"errors" => %{"value" => [_]}} = json_response(repeated, 422)
    refute inspect(repeated) =~ sentinel
  end

  test "stores ciphertext and resolves only this Floor's current referenced value", %{
    token: token,
    floor: floor,
    path: path
  } do
    value = "Bearer crm\tfixture"
    resource(token, :put, path <> "/crm-token", %{"value" => value})
    resource(token, :put, path <> "/crm-unused", %{"value" => "Bearer unused"})

    row = Repo.get_by!(Matara.Floors.Secret, floor_id: floor, name: "crm-token")
    refute row.ciphertext =~ value
    refute inspect(row) =~ row.ciphertext

    headers = %{"X-Tenant" => "acme", "Authorization" => %{"secret" => "crm-token"}}

    assert {:ok, [{"authorization", ^value}, {"x-tenant", "acme"}]} =
             Floors.resolve_secret_headers(floor, headers)

    other = resource(token, :post, "/floors", %{"name" => "Other Floor"})["id"]

    assert {:error, {:missing_secret, "crm-token"}} =
             Floors.resolve_secret_headers(other, headers)

    other_headers = Map.put(headers, "X-Other", %{"secret" => "crm-z-token"})

    assert {:error, {:missing_secret, "crm-token"}} =
             Floors.resolve_secret_headers(other, other_headers)

    assert resource(token, :get, "/floors/#{other}/secrets") == []

    replacement = "Bearer replacement"
    resource(token, :put, path <> "/crm-token", %{"value" => replacement})

    assert {:ok, [{"authorization", ^replacement}, {"x-tenant", "acme"}]} =
             Floors.resolve_secret_headers(floor, headers)

    Repo.update_all(Matara.Floors.Secret, set: [ciphertext: "corrupt"])
    assert {:error, :secret_unavailable} = Floors.resolve_secret_headers(floor, headers)

    assert {:ok, [{"x-tenant", "acme"}]} =
             Floors.resolve_secret_headers(floor, %{"X-Tenant" => "acme"})
  end

  describe "secrets key" do
    setup %{token: token, path: path} do
      resource(token, :put, path <> "/crm-token", %{"value" => "Bearer keyed"})
      original = Application.fetch_env!(:matara, :secrets_key)

      on_exit(fn ->
        Application.put_env(:matara, :secrets_key, original)
        Application.delete_env(:matara, :secrets_key_previous)
      end)

      %{original: original, headers: %{"Authorization" => %{"secret" => "crm-token"}}}
    end

    test "rotating SECRET_KEY_BASE leaves stored secrets readable", %{floor: floor, headers: h} do
      endpoint = Application.fetch_env!(:matara, MataraWeb.Endpoint)
      on_exit(fn -> Application.put_env(:matara, MataraWeb.Endpoint, endpoint) end)

      Application.put_env(
        :matara,
        MataraWeb.Endpoint,
        Keyword.put(endpoint, :secret_key_base, String.duplicate("rotated-", 12))
      )

      assert {:ok, [{"authorization", "Bearer keyed"}]} = Floors.resolve_secret_headers(floor, h)
    end

    test "an Extension key follows MATARA_SECRETS_KEY, not SECRET_KEY_BASE", %{
      token: token,
      original: original
    } do
      alias Matara.Extensions

      key =
        resource(token, :put, "/extensions/com.example.keyed", %{"address" => "http://x.test"})[
          "key"
        ]

      assert {:ok, %{key: ^key}} = Extensions.resolve("com.example.keyed")

      endpoint = Application.fetch_env!(:matara, MataraWeb.Endpoint)
      on_exit(fn -> Application.put_env(:matara, MataraWeb.Endpoint, endpoint) end)

      Application.put_env(
        :matara,
        MataraWeb.Endpoint,
        Keyword.put(endpoint, :secret_key_base, String.duplicate("rotated-", 12))
      )

      assert {:ok, %{key: ^key}} = Extensions.resolve("com.example.keyed")

      Application.put_env(:matara, :secrets_key, String.duplicate("n", 40))
      assert {:error, :extension_unavailable} = Extensions.resolve("com.example.keyed")

      Application.put_env(:matara, :secrets_key_previous, original)
      assert {:ok, 2} = Floors.reencrypt_all()
      Application.delete_env(:matara, :secrets_key_previous)
      assert {:ok, %{key: ^key}} = Extensions.resolve("com.example.keyed")
    end

    test "a wrong key gives secret_unavailable and no value", %{floor: floor, headers: h} do
      Application.put_env(:matara, :secrets_key, String.duplicate("w", 40))
      assert {:error, :secret_unavailable} = Floors.resolve_secret_headers(floor, h)
    end

    test "the previous key is read, the current key writes, re-encryption drops the previous",
         %{original: original, floor: floor, headers: h, token: token, path: path} do
      new = String.duplicate("n", 40)
      Application.put_env(:matara, :secrets_key, new)
      Application.put_env(:matara, :secrets_key_previous, original)
      assert {:ok, [{"authorization", "Bearer keyed"}]} = Floors.resolve_secret_headers(floor, h)

      resource(token, :put, path <> "/crm-new", %{"value" => "Bearer new"})
      Application.delete_env(:matara, :secrets_key_previous)
      assert {:error, :secret_unavailable} = Floors.resolve_secret_headers(floor, h)

      Application.put_env(:matara, :secrets_key_previous, original)
      assert {:ok, 2} = Floors.reencrypt_all()
      Application.delete_env(:matara, :secrets_key_previous)
      assert {:ok, [{"authorization", "Bearer keyed"}]} = Floors.resolve_secret_headers(floor, h)
    end

    test "re-encryption changes nothing when a value is unreadable", %{floor: floor} do
      Repo.update_all(Matara.Floors.Secret, set: [ciphertext: "corrupt"])
      assert {:error, 1} = Floors.reencrypt_all()

      assert Repo.get_by!(Matara.Floors.Secret, floor_id: floor, name: "crm-token").ciphertext ==
               "corrupt"
    end
  end

  test "Runtime and Runner credentials cannot access secret routes", context do
    %{owner: owner, token: token, revision: revision, path: path, floor: floor} = context
    runtime = runtime_fixture(owner)
    station(token, revision, [])
    root = submit(token, floor) |> json_response(201) |> get_in(["data", "root_item_id"])
    runner = resource(runtime, :post, "/items/#{root}/runner-token", %{"run" => 1})["token"]

    for {credential, status} <- [{runner, 403}, {runtime, 404}] do
      assert request(credential, :get, path) |> json_response(status)

      assert request(credential, :put, path <> "/crm-token", %{"value" => "Bearer fixture"})
             |> json_response(status)

      assert request(credential, :delete, path <> "/crm-token") |> json_response(status)

      assert request(credential, :get, "/revisions/#{revision}/secret-references")
             |> json_response(status)
    end
  end

  test "submission rolls back the freeze for a missing secret and the Floor page refreshes on mutation",
       %{
         owner: owner,
         token: token,
         path: path,
         floor: floor,
         revision: revision
       } do
    station(token, revision, [crm()])
    station(token, revision, [crm()], "support")
    value = "Bearer crm fixture private value"
    status = "/revisions/#{revision}/secret-references"

    assert %{
             "errors" => %{
               "detail" => "Station sales requires Floor secret crm-token, which is not set."
             }
           } =
             submit(token, floor) |> json_response(409)

    assert {:ok, %{frozen: false}} =
             Revisions.get_revision(Matara.Accounts.scope_for_user(owner), revision)

    assert resource(token, :get, "/orders") == []
    response = request(token, :get, status <> "?limit=1")

    assert %{"data" => [%{"name" => "crm-token", "set" => false}], "next_after" => nil} =
             json_response(response, 200)

    assert_operation_response(response, "list_secret_references")

    {:ok, view, _html} = live(log_in_user(build_conn(), owner), "/floors")
    assert has_element?(view, "#revision-#{revision}-secret-crm-token", "crm-token · missing")

    resource(token, :put, path <> "/crm-unused", %{"value" => "Bearer unused"})
    resource(token, :put, path <> "/crm-token", %{"value" => value})
    assert has_element?(view, "#revision-#{revision}-secret-crm-token", "crm-token · set")
    refute render(view) =~ value
    assert resource(token, :get, status) == [%{"name" => "crm-token", "set" => true}]
    assert submit(token, floor) |> json_response(201)

    fork = resource(token, :post, "/revisions/#{revision}/fork")["id"]

    assert resource(token, :get, "/revisions/#{fork}/secret-references") == [
             %{"name" => "crm-token", "set" => true}
           ]

    resource(token, :delete, path <> "/crm-token")
    assert has_element?(view, "#revision-#{revision}-secret-crm-token", "crm-token · missing")
    assert submit(token, floor) |> json_response(409)
  end

  defp crm do
    %{
      "name" => "crm",
      "url" => "http://host.docker.internal:8787/mcp",
      "headers" => %{"Authorization" => %{"secret" => "crm-token"}, "X-Tenant" => "acme"}
    }
  end

  defp station(token, revision, servers, name \\ "sales") do
    [%{"id" => group}] = resource(token, :get, "/revisions/#{revision}/groups")

    resource(token, :post, "/revisions/#{revision}/stations", %{
      "name" => name,
      "group_id" => group,
      "mcp_servers" => servers,
      "profiles" => [
        %{
          "name" => "standard",
          "model" => "gpt-6.2-sol",
          "when" => "Normal work",
          "harness" => "codex",
          "recommended" => true
        }
      ]
    })
  end

  defp submit(token, floor) do
    request(token, :post, "/orders", %{
      "floor_id" => floor,
      "title" => "CRM request",
      "request" => "Look up a CRM record",
      "budget_nano" => 100
    })
  end
end
